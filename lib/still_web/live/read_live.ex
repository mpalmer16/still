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
       native?: System.get_env("STILL_NATIVE") == "true",
       book: book,
       pdf?: book && book["format"] == "pdf",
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
          {:error, error} -> {:noreply, put_flash(socket, :error, Read.import_error(error))}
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
    Read.shelf()
  end

  defp annotation_label(%{"kind" => "bookmark"}), do: "Bookmark"
  defp annotation_label(%{"kind" => "favorite"}), do: "Favorite passage"
  defp annotation_label(%{"kind" => "highlight"}), do: "Highlight"
  defp annotation_label(%{"kind" => "note"}), do: "Note"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} room_color={@room_color} active="read" book_reader={@book != nil}>
      <section :if={!@book} class="read-library" aria-labelledby="read-title">
        <header class="read-library-heading">
          <h1 id="read-title">Library</h1>
          <form id="epub-import" phx-change="choose" phx-submit="import">
            <label for={@uploads.epub.ref} class="read-import">{if @native?,
              do: "Add EPUB or PDF",
              else: "Add EPUB"}</label>
            <.live_file_input upload={@uploads.epub} class="sr-only" />
            <button
              :if={!@native?}
              class="read-control"
              type="submit"
              disabled={@uploads.epub.entries == []}
            >Import</button>
            <p :for={error <- upload_errors(@uploads.epub)} role="alert">{upload_error(error)}</p>
            <p
              :for={entry <- @uploads.epub.entries}
              :if={upload_errors(@uploads.epub, entry) != []}
              role="alert"
            >
              {Enum.map_join(upload_errors(@uploads.epub, entry), " ", &upload_error/1)}
            </p>
            <p :for={entry <- @uploads.epub.entries} :if={!@native?} class="read-upload-name">
              {entry.client_name}
            </p>
          </form>
        </header>
        <p :if={@missing?} class="file-note">This book is no longer in the library.</p>
        <p :if={@library == []} class="read-library-empty">
          {if @native?,
            do: "Add an EPUB or PDF to start reading.",
            else: "Add an EPUB to start reading."}
        </p>
        <ul :if={@library != []} class="read-books">
          <li :for={book <- @library} class={if book["current"], do: "read-current"}>
            <.link navigate={~p"/read/books/#{book["id"]}"}>
              <span class="read-book-cover" aria-hidden="true">
                <img
                  :if={book["cover"]}
                  src={ReadContentController.asset_path(book["id"], book["cover"])}
                  alt=""
                  loading="lazy"
                />
                <span :if={!book["cover"]} class="read-cover-title">{book["title"]}</span>
              </span>
              <span class="read-book-title">{book["title"]}</span>

              <span :if={book["author"]} class="read-book-author">{book["author"]}</span>
              <small class="read-book-location">
                {if book["format"] == "pdf", do: "PDF", else: "EPUB"}<span :if={
                  book["location_label"]
                }> · {book["location_label"]}</span>
              </small>
              <small :if={book["position"]} class="read-book-resume">Continue reading
              <span aria-hidden="true">→</span></small>
            </.link>
          </li>
        </ul>
      </section>

      <section
        :if={@pdf?}
        id={"pdf-" <> @book["id"]}
        phx-hook="PdfReader"
        data-book={@book["id"]}
        data-title={@book["title"]}
        data-page={(@position && @position["page"]) || 0}
        class="read-reader"
      >
        <header class="read-toolbar">
          <.link navigate={~p"/read"} class="read-control">← Library</.link>
          <h1>{@book["title"]}</h1>
        </header>
        <p class="file-note" role="status">
          {if @native?, do: "Opening PDF…", else: "Open this PDF in the Still Mac app."}
        </p>
      </section>

      <div
        :if={@book && !@pdf?}
        id={"reader-" <> @book["id"]}
        phx-hook="EpubReader"
        class="read-reader"
        data-position={Jason.encode!(@position)}
        phx-mounted={
          JS.ignore_attributes(["data-paper", "data-reading-mode", "data-contents-open", "style"])
        }
      >
        <header class="read-toolbar">
          <.link navigate={~p"/read"} class="read-control">← Library</.link>
          <h1 title={@book["title"]}>{@book["title"]}</h1>
          <div class="read-tools">
            <button
              type="button"
              class="read-control"
              data-read-drawer
              aria-controls="read-contents"
              aria-expanded="false"
              phx-mounted={JS.ignore_attributes("aria-expanded")}
            >Contents</button>
            <form data-annotation-form class="read-bookmark">
              <button type="submit" name="kind" value="bookmark" class="read-control">Bookmark</button>
            </form>
            <details class="read-mark-menu" phx-mounted={JS.ignore_attributes("open")}>
              <summary class="read-control">Annotate</summary>
              <form data-annotation-form class="read-mark-panel">
                <div class="read-actions">
                  <button type="submit" name="kind" value="highlight" class="read-control">Highlight</button>
                  <button type="submit" name="kind" value="favorite" class="read-control">Favorite</button>
                </div>
                <details class="read-note" phx-mounted={JS.ignore_attributes("open")}>
                  <summary class="read-control">Add a note</summary>
                  <label for="reading-note" class="sr-only">Reading note</label>
                  <textarea
                    id="reading-note"
                    name="note"
                    maxlength="4000"
                    rows="3"
                    placeholder="Write a note…"
                  ></textarea>
                  <button type="submit" name="kind" value="note" class="read-control">Save note</button>
                </details>
              </form>
            </details>
            <details class="read-settings" phx-mounted={JS.ignore_attributes("open")}>
              <summary class="read-control">Reading settings</summary>
              <div class="read-mark-panel">
                <button
                  type="button"
                  class="read-control"
                  data-read-mode
                  aria-pressed="false"
                  phx-mounted={JS.ignore_attributes("aria-pressed")}
                >Page turns</button>
                <div class="read-type-controls" role="group" aria-label="Reading text size">
                  <button
                    type="button"
                    class="read-control"
                    data-read-size="-10"
                    aria-label="Smaller text"
                  >A−</button>
                  <output id="read-text-size" phx-update="ignore" aria-live="polite">100%</output>
                  <button
                    type="button"
                    class="read-control"
                    data-read-size="10"
                    aria-label="Larger text"
                  >A+</button>
                </div>
                <button
                  type="button"
                  class="read-control"
                  data-read-paper
                  aria-pressed="false"
                  phx-mounted={JS.ignore_attributes("aria-pressed")}
                >Light page</button>
              </div>
            </details>
          </div>
        </header>
        <aside
          id="read-contents"
          hidden
          class="read-drawer"
          aria-labelledby="read-contents-title"
          phx-mounted={JS.ignore_attributes("hidden")}
        >
          <header>
            <h2 id="read-contents-title">Contents</h2>
            <button type="button" class="read-control" data-close-contents>Close</button>
          </header>
          <p :if={@book["author"]} class="read-byline">{@book["author"]}</p>
          <details class="read-saved" phx-mounted={JS.ignore_attributes("open")}>
            <summary>Saved passages</summary>
            <p :if={@annotations == []}>No saved passages yet.</p>
            <ul role="list">
              <li :for={{id, mark} <- @annotations} data-reading-mark={Jason.encode!(mark)}>
                <button type="button" data-jump-file={mark["file"]} data-jump-offset={mark["offset"]}>
                  {annotation_label(mark)}
                </button>
                <blockquote :if={mark["quote"] != ""}>{mark["quote"]}</blockquote>
                <p :if={mark["note"] != ""}>{mark["note"]}</p>
                <button
                  type="button"
                  class="read-control"
                  phx-click="remove-mark"
                  phx-value-id={id}
                  aria-label={"Remove " <> annotation_label(mark)}
                >Remove</button>
              </li>
            </ul>
          </details>
          <ul class="read-contents" role="list">
            <li :for={entry <- @book["toc"]}>
              <button
                type="button"
                data-jump-file={entry["file"]}
                data-jump-fragment={entry["fragment"]}
                phx-mounted={JS.ignore_attributes("aria-current")}
              >
                {entry["label"]}
              </button>
            </li>
          </ul>
        </aside>
        <div class="read-pages" id={"pages-" <> @book["id"]} phx-update="ignore">
          <div class="read-page-window">
            <p class="read-page-message" role="status">Opening {@book["title"]}…</p>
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
        <nav class="read-page-turns" aria-label="Page turns">
          <button type="button" class="read-control" data-turn="-1">← Previous</button>
          <output
            class="read-page-status"
            aria-live="polite"
            phx-update="ignore"
            id="read-page-status"
          ></output>
          <button type="button" class="read-control" data-turn="1">Next →</button>
        </nav>
      </div>
    </Layouts.app>
    """
  end

  defp upload_error(:too_large), do: "The EPUB must be 24 MB or smaller."
  defp upload_error(:not_accepted), do: "Choose an .epub file."
  defp upload_error(:too_many_files), do: "Choose one EPUB at a time."
  defp upload_error(_), do: "Still couldn’t upload this EPUB."
end
