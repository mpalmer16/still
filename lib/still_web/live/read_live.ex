defmodule StillWeb.ReadLive do
  use StillWeb, :live_view

  alias Still.Read
  alias StillWeb.ReadContentController

  @impl true
  def mount(params, _, socket) do
    book = if params["id"], do: Read.get(params["id"])

    {:ok,
     socket
     |> assign(
       page_title: if(book, do: book["title"], else: "Read"),
       book: book,
       missing?: params["id"] != nil and is_nil(book),
       library: if(book, do: [], else: library()),
       position: if(book, do: Read.position(book["id"])),
       annotations: if(book, do: Read.annotations(book["id"]), else: [])
     )
     |> allow_upload(:epub, accept: ~w(.epub), max_file_size: Read.upload_limit())}
  end

  @impl true
  def handle_event("choose", _, socket), do: {:noreply, socket}

  def handle_event("import", _, socket) do
    case uploaded_entries(socket, :epub) do
      {[_], []} ->
        [result] =
          consume_uploaded_entries(socket, :epub, fn %{path: path}, _ ->
            {:ok, Read.import_file(path)}
          end)

        case result do
          {:ok, _} -> {:noreply, assign(socket, :library, library())}
          {:error, error} -> {:noreply, put_flash(socket, :error, import_error(error))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("position", params, %{assigns: %{book: %{"id" => id}}} = socket) do
    Read.save_position(id, params)
    {:noreply, socket}
  end

  def handle_event("annotate", params, %{assigns: %{book: %{"id" => id}}} = socket) do
    case Read.annotate(id, params) do
      {:ok, _} ->
        {:reply, %{saved: true}, assign(socket, :annotations, Read.annotations(id))}

      _ ->
        {:reply, %{saved: false},
         put_flash(socket, :error, "Select text to highlight or enter a note.")}
    end
  end

  def handle_event("remove-mark", %{"id" => mark}, %{assigns: %{book: %{"id" => id}}} = socket) do
    Read.delete_annotation(id, mark)
    {:noreply, assign(socket, :annotations, Read.annotations(id))}
  end

  defp library do
    Enum.map(Read.library(), fn book -> Map.put(book, "position", Read.position(book["id"])) end)
  end

  defp import_error(:encrypted), do: "This EPUB contains encrypted content."
  defp import_error(:size), do: "This EPUB exceeds the import limits."

  defp import_error(_),
    do: "Still couldn’t open this EPUB. Choose an unencrypted EPUB with readable text."

  defp annotation_label(%{"kind" => "bookmark"}), do: "Bookmark"
  defp annotation_label(%{"kind" => "favorite"}), do: "Favorite passage"
  defp annotation_label(%{"kind" => "highlight"}), do: "Highlight"
  defp annotation_label(%{"kind" => "note"}), do: "Note"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} room_color={@room_color} active="read">
      <section :if={!@book} class="read-library" aria-labelledby="read-title">
        <h1 id="read-title">Read</h1>
        <p :if={@missing?}>This book is no longer in the library.</p>
        <form id="epub-import" phx-change="choose" phx-submit="import">
          <label for={@uploads.epub.ref}>Add an EPUB</label>
          <.live_file_input upload={@uploads.epub} />
          <button type="submit" disabled={@uploads.epub.entries == []}>Import</button>
          <p :for={error <- upload_errors(@uploads.epub)} role="alert">{upload_error(error)}</p>
          <p
            :for={entry <- @uploads.epub.entries}
            :if={upload_errors(@uploads.epub, entry) != []}
            role="alert"
          >
            {Enum.map_join(upload_errors(@uploads.epub, entry), " ", &upload_error/1)}
          </p>
        </form>
        <ul class="read-books">
          <li :for={book <- @library}>
            <.link navigate={~p"/read/books/#{book["id"]}"}>
              <img
                :if={book["cover"]}
                src={ReadContentController.asset_path(book["id"], book["cover"])}
                alt=""
                loading="lazy"
              />
              <span class="read-book-title">{book["title"]}</span>
              <span :if={book["author"]}>{book["author"]}</span>
              <small :if={book["position"]}>Continue reading</small>
            </.link>
          </li>
        </ul>
      </section>

      <div
        :if={@book}
        id={"reader-" <> @book["id"]}
        phx-hook="EpubReader"
        class="read-reader"
        data-position={Jason.encode!(@position)}
      >
        <aside class="read-sidebar">
          <.link navigate={~p"/read"}>← Library</.link>
          <h1>{@book["title"]}</h1>
          <p :if={@book["author"]}>{@book["author"]}</p>
          <form data-annotation-form>
            <div class="read-actions">
              <button type="submit" name="kind" value="bookmark">Bookmark</button>
              <button type="submit" name="kind" value="favorite">Favorite passage</button>
              <button type="submit" name="kind" value="highlight">Highlight selection</button>
            </div>
            <label for="reading-note">Reading note</label>
            <textarea id="reading-note" name="note" maxlength="4000" rows="2"></textarea>
            <button type="submit" name="kind" value="note">Save note</button>
          </form>
          <details open>
            <summary>Contents</summary>
            <ol>
              <li :for={entry <- @book["toc"]}>
                <button
                  type="button"
                  data-jump-file={entry["file"]}
                  data-jump-fragment={entry["fragment"]}
                >
                  {entry["label"]}
                </button>
              </li>
            </ol>
          </details>
          <details open>
            <summary>Saved passages</summary>
            <ul>
              <li :for={{id, mark} <- @annotations} data-reading-mark={Jason.encode!(mark)}>
                <button type="button" data-jump-file={mark["file"]} data-jump-offset={mark["offset"]}>
                  {annotation_label(mark)}
                </button>
                <blockquote :if={mark["quote"] != ""}>{mark["quote"]}</blockquote>
                <p :if={mark["note"] != ""}>{mark["note"]}</p>
                <button
                  type="button"
                  phx-click="remove-mark"
                  phx-value-id={id}
                  aria-label={"Remove " <> annotation_label(mark)}
                >Remove</button>
              </li>
            </ul>
          </details>
        </aside>
        <div class="read-pages" id={"pages-" <> @book["id"]} phx-update="ignore">
          <iframe
            :for={{file, index} <- Enum.with_index(@book["spine"], 1)}
            title={"Section #{index} of #{@book["title"]}"}
            data-file={file}
            data-src={ReadContentController.asset_path(@book["id"], file)}
            sandbox="allow-same-origin"
            referrerpolicy="no-referrer"
          ></iframe>
        </div>
      </div>
    </Layouts.app>
    """
  end

  defp upload_error(:too_large), do: "The EPUB must be 24 MB or smaller."
  defp upload_error(:not_accepted), do: "Choose an .epub file."
  defp upload_error(:too_many_files), do: "Choose one EPUB at a time."
  defp upload_error(_), do: "Still couldn’t upload this EPUB."
end
