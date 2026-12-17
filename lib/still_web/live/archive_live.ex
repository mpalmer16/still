defmodule StillWeb.ArchiveLive do
  use StillWeb, :live_view
  alias Still.Writing
  alias Still.Writing.ReadingPlace
  alias StillWeb.ReadingLinks
  @page_size 40

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:query, "")
     |> assign(:earlier, false)
     |> assign(:written, false)
     |> assign(:reading_bookmark, nil)
     |> assign(:offset, 0)
     |> assign(:collection_problem, nil)
     |> stream(:results, [])}
  end

  @impl true
  def handle_params(%{"written" => "1"}, _uri, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/writing")}

  def handle_params(params, _uri, socket) do
    Writing.with_collection_snapshot(fn -> load_results(params, socket) end)
  end

  defp load_results(params, socket) do
    query = Writing.search_query(params["q"])
    earlier = params["earlier"] == "1"
    written = params["written"] == "1"
    tag = Writing.search_query(params["tag"])
    set_aside = params["aside"] == "1"

    shown_count = normalized_shown(params["shown"])

    results =
      Writing.find_entry_window(
        query: query,
        tag: tag,
        earlier: earlier,
        scope: if(set_aside, do: :set_aside, else: :all),
        limit: shown_count + 1
      )

    shown = Enum.take(results, shown_count)
    selected_at = params["at"]
    entries = Enum.map(shown, & &1.entry)
    tags = Writing.Tags.by_entry(entries)
    aside = Writing.SetAside.keep_only(entries) |> MapSet.new(& &1.id)
    focused = Still.Correspondence.writing_status(Still.Storage.collection_location()).focused

    shown =
      Enum.map(shown, fn result ->
        entry = result.entry

        Map.merge(result, %{
          tags: Map.get(tags, entry.id, []),
          aside: MapSet.member?(aside, entry.id),
          focused: focused[entry.file_id] == true
        })
      end)

    {:noreply,
     socket
     |> assign(:page_title, if(written, do: "Saved writing", else: "Find"))
     |> assign(:query, query)
     |> assign(:collection_problem, Writing.refresh_files())
     |> assign(:earlier, earlier)
     |> assign(:written, written)
     |> assign(:tag, tag)
     |> assign(:tags, Writing.Tags.names())
     |> assign(:set_aside, set_aside)
     |> assign(:form, to_form(%{"query" => query}, as: :search))
     |> assign(:offset, length(shown))
     |> assign(:shown_count, shown_count)
     |> assign(:selected_at, selected_at)
     |> assign(:reading_bookmark, ReadingPlace.last())
     |> assign(:more?, length(results) > shown_count)
     |> assign(:empty?, shown == [])
     |> stream(:results, shown, reset: true)}
  end

  @impl true
  def handle_event("retry", _, socket) do
    handle_params(
      %{
        "tag" => socket.assigns.tag,
        "aside" => if(socket.assigns.set_aside, do: "1"),
        "q" => socket.assigns.query,
        "earlier" => if(socket.assigns.earlier, do: "1", else: "0"),
        "shown" => socket.assigns.shown_count
      },
      nil,
      socket
    )
  end

  def handle_event("search", %{"search" => attrs}, socket) do
    params =
      search_params(
        attrs["query"] || "",
        attrs["earlier"] in ["true", "1"],
        Map.get(attrs, "written", to_string(socket.assigns.written)) in ["true", "1"]
      ) ++ if(socket.assigns.set_aside, do: [aside: "1"], else: [])

    tag = Writing.search_query(attrs["tag"])
    params = if tag == "", do: params, else: Keyword.put(params, :tag, tag)
    path = if params == [], do: ~p"/pages", else: ~p"/pages?#{params}"
    {:noreply, push_patch(socket, to: path)}
  end

  def handle_event("more", _, socket) do
    handle_params(
      %{
        "tag" => socket.assigns.tag,
        "aside" => if(socket.assigns.set_aside, do: "1"),
        "q" => socket.assigns.query,
        "earlier" => if(socket.assigns.earlier, do: "1", else: "0"),
        "shown" => socket.assigns.shown_count + @page_size
      },
      nil,
      socket
    )
  end

  def handle_event(
        "mark_set_aside_for_correspondence",
        %{"id" => id},
        %{assigns: %{set_aside: true}} = socket
      ) do
    result =
      with {number, ""} when number > 0 and number <= 9_223_372_036_854_775_807 <-
             Integer.parse(id),
           %Writing.Entry{} = entry <- Writing.get_entry(number),
           true <- Writing.SetAside.marked?(entry) do
        Still.Correspondence.focus_entry(Still.Storage.collection_location(), entry)
      else
        _ -> {:error, "Reopen Set aside before marking this piece."}
      end

    case result do
      :ok -> {:noreply, put_flash(socket, :info, "Marked for Correspondence.")}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp notebook?(entry), do: is_binary(entry.notebook) && String.trim(entry.notebook) != ""

  defp normalized_shown(value) do
    parsed =
      case Integer.parse(to_string(value || "40")) do
        {n, ""} -> n
        _ -> 40
      end

    parsed |> max(40) |> min(5_000) |> then(&(div(&1 + 39, 40) * 40))
  end

  defp search_params(query, earlier, written) do
    if(String.trim(query) == "", do: [], else: [q: query]) ++
      if(earlier, do: [earlier: "1"], else: []) ++ if(written, do: [written: "1"], else: [])
  end

  defp result_path(result, query, earlier, written, shown, set_aside, tag) do
    context = %{
      "from" => "find",
      "tag" => tag,
      "q" => query,
      "earlier" => earlier,
      "written" => written,
      "aside" => if(set_aside, do: "1"),
      "shown" => max(shown, @page_size),
      "at" => result_anchor(result),
      "version" => if(result.version, do: result.version.id)
    }

    ReadingLinks.find_result(result, context) <>
      if(result.line, do: "#passage-#{result.line}", else: "#reading-title")
  end

  defp result_anchor(%{version: nil, entry: entry}), do: "current-#{entry.id}"
  defp result_anchor(%{version: version}), do: "version-#{version.id}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      active="pages"
      room_color={@room_color}
      light_open={@light_open}
      room_letters={@room_letters}
      letters_open={@letters_open}
      landscape_open={@landscape_open}
      places={@places}
      place={@place}
      return_writing={@return_writing}
      return_beside={@return_beside}
      return_list={@return_list}
    >
      <div class="archive-room">
        <header class="archive-heading">
          <h1>{if @written, do: "Saved writing.", else: "Find."}</h1>
          <div class="archive-heading-actions">
            <.link navigate={~p"/notebooks"} class="quiet-link">Browse notebooks</.link>
            <.link
              :if={@reading_bookmark}
              navigate={ReadingLinks.resume(@reading_bookmark)}
              id="continue-reading"
              class="quiet-link"
            >Continue reading</.link>
          </div>
          <p :if={@collection_problem} id="search-collection-problem" role="alert">
            {@collection_problem}
            <button type="button" phx-click="retry" class="quiet-link">Try again</button>
          </p>
        </header>
        <p :if={@written} class="archive-hint">
          Choose Save to write these words to your selected folder. Unsaved drafts remain on this
          Mac for recovery.
        </p>
        <nav class="archive-scopes" aria-label="Writing to browse">
          <.link
            id="all-writing"
            patch={~p"/pages"}
            aria-current={if !@set_aside, do: "page"}
            class="quiet-link"
          >All writing</.link>
          <.link
            id="set-aside-view"
            patch={~p"/pages?aside=1"}
            aria-current={if @set_aside, do: "page"}
            class="quiet-link"
          >Set aside</.link>
          <.link
            id="saved-writing"
            navigate={~p"/writing"}
            aria-current={if @written, do: "page"}
            class="quiet-link"
          >Saved writing</.link>
        </nav>
        <.form
          for={@form}
          id="search-form"
          phx-change="search"
          phx-submit="search"
          class="search-form"
          role="search"
        >
          <.input
            field={@form[:query]}
            type="search"
            id="search-query"
            class="search-input"
            placeholder="A title, a phrase, a few words"
            aria-label="Search writing"
            aria-describedby="search-hint"
            autocomplete="off"
            autofocus={is_nil(@selected_at)}
            phx-mounted={JS.focus(to: "#search-query")}
            phx-debounce="120"
          />
          <span class="search-mark" aria-hidden="true"></span>
          <p id="search-hint" class="search-hint">Remembered words can be anywhere in the piece.</p>
          <input type="hidden" name="search[written]" value={to_string(@written)} />
          <input type="hidden" name="search[earlier]" value="false" />
          <label class="search-earlier" for="search-earlier">
            <input
              id="search-earlier"
              type="checkbox"
              name="search[earlier]"
              value="true"
              checked={@earlier}
            /> Include earlier words
          </label>
          <label :if={@tags != [] or @tag != ""} class="tag-filter">
            Tag
            <select name="search[tag]" id="search-tag">
              <option value="">All tags</option>
              <option
                :for={tag <- Enum.uniq(@tags ++ List.wrap(if @tag != "", do: @tag))}
                selected={tag == @tag}
                value={tag}
              >
                {tag}
              </option>
            </select>
          </label>
        </.form>
        <p id="search-status" class="sr-only" role="status" aria-live="polite" aria-atomic="true">
          {cond do
            @collection_problem ->
              "Search is unavailable. Try again when the collection is available."

            @empty? ->
              "No matches."

            true ->
              "#{@offset} results shown#{if @more?, do: "; more available", else: ""}."
          end}
        </p>
        <div :if={!@collection_problem} id="entry-list" phx-update="stream" class="entry-list">
          <div
            :for={{id, result} <- @streams.results}
            id={id}
            aria-current={if @selected_at == result_anchor(result), do: "location"}
          >
            <.link
              id={"link-#{id}"}
              navigate={
                result_path(result, @query, @earlier, @written, @shown_count, @set_aside, @tag)
              }
              class="entry-row"
              phx-mounted={if @selected_at == result_anchor(result), do: JS.focus(to: "#link-#{id}")}
            >
              <span :if={result.version} class="entry-date earlier-label">
                Earlier words · saved
                <time datetime={DateTime.to_iso8601(result.version.inserted_at)}>{Calendar.strftime(
                  result.version.inserted_at,
                  "%B %d, %Y · %H:%M UTC"
                )}</time>
              </span>
              <span :if={notebook?(result.entry)} class="entry-date entry-notebook">{Writing.reference_label(
                result.entry
              )}{if !result.version &&
                      result.entry.returned_at,
                    do: " & now"}</span>
              <span
                :if={!result.version && result.entry.origin == "before" && !notebook?(result.entry)}
                class="entry-date"
              >from before{if result.entry.returned_at,
                do: " & now"}</span>
              <time
                :if={
                  !result.version && result.entry.origin != "before" && is_nil(result.entry.file_id) &&
                    !notebook?(result.entry)
                }
                class="entry-date"
                datetime={DateTime.to_iso8601(result.entry.inserted_at)}
              >{Calendar.strftime(result.entry.inserted_at, "%B %d, %Y")}</time>
              <span class="entry-opening"><.highlight text={result.title} query={@query} /></span>
              <span :if={result.excerpt != ""} class="entry-excerpt"><.highlight
                text={result.excerpt}
                query={@query}
              /></span>
              <span
                :if={!result.version && (result.tags != [] || result.aside || result.focused)}
                class="result-marks"
              >
                <span :if={result.aside && !@set_aside}>Set aside</span>
                <span :if={result.focused}>Correspondence</span>
                <span :for={tag <- result.tags} class="result-tag">{tag}</span>
              </span>
            </.link>
            <button
              :if={
                @set_aside && !result.focused && !result.version &&
                  (result.entry.file_id || result.entry.origin == "before")
              }
              type="button"
              class="quiet-link set-aside-correspondence"
              phx-click="mark_set_aside_for_correspondence"
              phx-value-id={result.entry.id}
            >
              {if result.entry.file_id,
                do: "Mark for Correspondence",
                else: "Keep a copy for Correspondence"}
            </button>
          </div>
        </div>
        <p :if={@empty? && !@collection_problem} class="archive-empty">
          {cond do
            @tag != "" -> "No matches for this tag. Try All tags."
            @query != "" -> "Nothing with those words yet."
            @set_aside -> "Pieces you set aside will appear here."
            @written -> "Your writing will be here when you begin."
            true -> "The first page is waiting."
          end}
        </p>
        <button
          :if={@more? && !@collection_problem}
          id="more-pages"
          type="button"
          phx-click="more"
          class="more-link"
        >Keep looking</button>
        <div class="archive-foot">
          <.link id="storage-settings" navigate={~p"/storage"} class="quiet-link">Storage &amp; Backups</.link><.link
            navigate={~p"/"}
            class="quiet-link"
          >Write now</.link>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
