defmodule StillWeb.WritingLive do
  use StillWeb, :live_view
  alias Still.{Correspondence, Desk, Poems, Storage, Writing}
  alias Still.Writing.Attention
  alias Still.Writing.PoemReferences
  alias Still.Writing.Exports
  alias StillWeb.ReadingLinks

  @impl true
  def mount(_, _, socket) do
    {:ok,
     assign(socket,
       recovery_waiting: false,
       client_dirty: false,
       reported_cursor: nil,
       recovery_problem: nil,
       gravity_field: [],
       field_waiting: [],
       field_transition: nil,
       gravity_timer: nil,
       resume_active: false,
       reading_echo: nil,
       echo_attention: nil,
       listening_line: nil,
       linked_segments: [],
       reference_generation: 0,
       reference_timer: nil,
       picker_open: false,
       picker_query: "",
       picker_pieces: [],
       picker_results: [],
       picker_selected: nil,
       picker_problem: nil,
       reference_return: nil,
       notebook: nil,
       notebook_entry: nil,
       notebook_context: %{},
       notebook_return: nil,
       packet_return: nil,
       notebook_edit_path: nil,
       notebook_sidebar_open: false,
       native_exports?:
         System.get_env("STILL_NATIVE") == "true" ||
           Application.get_env(:still, :native_controls, false),
       export_notice: nil,
       last_export: nil,
       pdf_exporting?: false,
       pdf_request: nil,
       piece_find_open: false,
       piece_find_query: "",
       piece_find_target_line: nil,
       placement_options: nil,
       placement_preview: nil,
       placement_draft: %{},
       unplaced_requested?: false
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    Writing.with_collection_snapshot(fn -> load_params(params, socket) end, recover: true)
  end

  defp load_params(params, socket) do
    location = Storage.collection_location()
    discovery_problem = Still.Writing.Discovery.problem(location)
    {result, resume?, beside} = opening(socket.assigns.live_action, params, location)
    if socket.assigns.gravity_timer, do: Process.cancel_timer(socket.assigns.gravity_timer)
    if socket.assigns.reference_timer, do: Process.cancel_timer(socket.assigns.reference_timer)

    case result do
      {:ok, piece} ->
        notebook_view = notebook_view(piece, params)

        if socket.assigns.live_action == :show && notebook_view do
          {:noreply, push_navigate(socket, to: notebook_view.return_path, replace: true)}
        else
          # A save patch acknowledges the submitted words without replacing newer typing.
          same_editor? =
            socket.assigns[:piece] && socket.assigns.piece.id == piece.id &&
              socket.assigns.live_action == :edit && socket.assigns[:editing]

          editing = socket.assigns.live_action != :show
          reading_echo = if editing, do: nil, else: Writing.saved_echo(piece)
          history = if piece.token, do: Poems.revisions(location, piece.id), else: {:ok, []}

          {revisions, problem} =
            case history do
              {:ok, values} -> {values, nil}
              {:error, message} -> {[], message}
            end

          status = Correspondence.writing_status(location)
          cursor_problem = if editing && connected?(socket), do: remember(location, piece, beside)
          placement_options = placement_options(location, piece)

          {:noreply,
           socket
           |> assign(
             piece: piece,
             notebook: notebook_view && notebook_view.notebook,
             notebook_entry: notebook_view && notebook_view.entry,
             notebook_context: if(notebook_view, do: notebook_view.context, else: %{}),
             notebook_return: notebook_view && notebook_view.return_path,
             packet_return: packet_return(location, piece, params["packet"]),
             notebook_edit_path: notebook_view && notebook_view.edit_path,
             notebook_sidebar_open: false,
             piece_find_open: false,
             piece_find_query: "",
             piece_find_target_line: nil,
             submission_focus: Map.get(status.focused, piece.id, false),
             packet_placements: Map.get(status.placements, piece.id, []),
             submitted: MapSet.member?(status.submitted, piece.id),
             draft: words(piece),
             location: location,
             save_location:
               if(piece.token,
                 do: Still.Writing.Files.save_location(location, piece.relative_path),
                 else: draft_save_location(location, words(piece))
               ),
             editing: editing,
             wander_return:
               if(
                 socket.assigns.live_action == :edit && params["from"] == "wander" &&
                   piece.entry_id,
                 do: ReadingLinks.wander(piece.entry_id)
               ),
             notebooks: Writing.notebooks(),
             draft_key: draft_key(location, piece),
             dirty: false,
             client_dirty: false,
             reported_cursor: {piece.id, piece.token, false},
             problem:
               problem || cursor_problem || discovery_problem ||
                 if(same_editor?, do: socket.assigns.problem),
             revisions: revisions,
             notice: if(same_editor?, do: socket.assigns.notice),
             recovery_waiting: false,
             placement_options: placement_options,
             placement_draft: %{
               "section" =>
                 if(Map.get(piece, :unplaced), do: "unplaced", else: piece.notebook || "unplaced"),
               "list_label" =>
                 if(placement_options, do: placement_label(piece, placement_options), else: "")
             },
             placement_preview: nil,
             unplaced_requested?: is_nil(piece.token) && Map.get(piece, :unplaced, false),
             resume_active: resume?,
             entry: if(!editing && piece.entry_id, do: Writing.get_entry(piece.entry_id)),
             reading_echo: reading_echo,
             echo_attention: if(same_editor?, do: socket.assigns.echo_attention),
             listening_line: nil,
             beside: beside,
             page_title:
               if(editing,
                 do:
                   if(notebook_view, do: "Edit · " <> notebook_view.notebook.label, else: "Write"),
                 else: Poems.display_title(piece)
               ),
             delete_confirm: false
           )
           |> assign(
             reference_timer: nil,
             export_notice: if(same_editor?, do: socket.assigns.export_notice),
             last_export: if(same_editor?, do: socket.assigns.last_export),
             reference_return:
               reference_return(params["reference_return"]) ||
                 if(same_editor?, do: socket.assigns.reference_return)
           )
           |> put_references(piece.body, refresh: !same_editor?)
           |> maybe_reset_field(same_editor?)
           |> settle(piece.body)}
        end

      {:error, message} ->
        {:noreply,
         assign(socket,
           piece: nil,
           location: location,
           problem: message || discovery_problem,
           page_title: "Write",
           gravity_field: [],
           reading_echo: nil,
           editing: false
         )}
    end
  end

  defp opening(:now, %{"after" => id, "token" => token}, location),
    do: {Still.Writing.Files.new_after(location, id, token), false, nil}

  defp opening(:now, %{"after" => _}, _location),
    do: {{:error, "Reopen the saved piece before starting its next page."}, false, nil}

  defp opening(:now, %{"new" => "1"} = params, location),
    do: {{:ok, Poems.new(location)}, false, historical_beside(params["beside"])}

  defp opening(:now, %{"unplaced" => "true", "notebook" => notebook_id}, location) do
    piece = Poems.new(location)
    notebook_id = integer_or_nil(notebook_id)
    {{:ok, %{piece | notebook_id: notebook_id, unplaced: true}}, false, nil}
  end

  defp opening(:now, %{"resume_new" => "1"}, location),
    do: {{:ok, Poems.new(location)}, true, nil}

  defp opening(:new, params, location),
    do: {{:ok, Poems.new(location)}, false, historical_beside(params["beside"])}

  defp opening(:now, %{"beside" => id}, location),
    do: {{:ok, Poems.new(location)}, false, historical_beside(id)}

  defp opening(:now, _, location) do
    case Desk.for_write(location) do
      {:ok, %{saved: true, id: id, beside: beside}} ->
        {Poems.get(location, id), true, historical_beside(beside)}

      {:ok, %{saved: false, id: id, beside: beside}} ->
        {{:ok, %{Poems.new(location) | id: id}}, true, historical_beside(beside)}

      {:ok, nil} ->
        {{:ok, Poems.new(location)}, false, nil}

      {:error, message} ->
        {{:error, message}, false, nil}
    end
  end

  defp opening(_, params, location) do
    requested_id = params["id"]

    beside =
      case Desk.current(location) do
        {:ok, %{id: id, beside: beside}} when id == requested_id -> historical_beside(beside)
        _ -> nil
      end

    {Poems.get(location, params["id"]), true, beside}
  end

  defp historical_beside(id) when is_binary(id) do
    case Integer.parse(id) do
      {number, ""} -> historical_beside(number)
      _ -> nil
    end
  end

  defp historical_beside(id) when is_integer(id) do
    case Writing.get_entry(id) do
      %{origin: "before"} = entry -> entry
      _ -> nil
    end
  end

  defp historical_beside(_), do: nil

  defp remember(location, piece, beside, dirty \\ false) do
    case Desk.remember(location, %{
           id: piece.id,
           saved: piece.token != nil,
           beside: beside && beside.id,
           dirty: dirty
         }) do
      :ok -> nil
      {:error, message} -> message
    end
  end

  defp remember_editor(socket, dirty) do
    piece = socket.assigns.piece
    state = {piece && piece.id, piece && piece.token, dirty}

    if socket.assigns.editing && piece && state != socket.assigns.reported_cursor do
      case remember(socket.assigns.location, piece, socket.assigns.beside, dirty) do
        nil -> assign(socket, reported_cursor: state)
        message -> assign(socket, recovery_problem: message)
      end
    else
      socket
    end
  end

  @impl true
  def handle_event(
        "toggle_submission_focus",
        _,
        %{assigns: %{piece: %{token: token} = piece}} = socket
      )
      when is_binary(token) do
    marked? = !socket.assigns.submission_focus

    case Correspondence.set_focus(socket.assigns.location, piece.id, marked?) do
      :ok -> {:noreply, assign(socket, submission_focus: marked?)}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("writing_changed", %{"writing" => attrs}, socket) do
    draft = draft_words(attrs, socket.assigns.piece)

    draft =
      if is_nil(socket.assigns.piece.token) and draft.unplaced != socket.assigns.draft.unplaced,
        do: %{draft | relative_path: "", destination_folder: ""},
        else: draft

    socket =
      if is_nil(socket.assigns.piece.token) and
           Map.take(draft, [:unplaced, :relative_path, :notebook_id, :destination_folder]) !=
             Map.take(socket.assigns.draft, [
               :unplaced,
               :relative_path,
               :notebook_id,
               :destination_folder
             ]) do
        assign(socket,
          unplaced_requested?: draft.unplaced == "true",
          save_location: draft_save_location(socket.assigns.location, draft)
        )
      else
        socket
      end

    {:noreply,
     socket
     |> assign(
       draft: draft,
       dirty: draft != words(socket.assigns.piece),
       client_dirty: draft != words(socket.assigns.piece),
       notice: nil
     )
     |> remember_editor(draft != words(socket.assigns.piece) or socket.assigns.recovery_waiting)
     |> put_references(draft.body)
     |> then(fn updated ->
       if draft.body != socket.assigns.draft.body, do: settle(updated, draft.body), else: updated
     end)}
  end

  def handle_event("poem_structure_changed", %{"body" => body}, socket) when is_binary(body) do
    attrs = Map.new(socket.assigns.draft, fn {key, value} -> {to_string(key), value} end)
    handle_event("writing_changed", %{"writing" => Map.put(attrs, "body", body)}, socket)
  end

  def handle_event("open_poem_picker", _, %{assigns: %{editing: true}} = socket) do
    {pieces, problem} =
      case Poems.list_read_only(socket.assigns.location) do
        {:ok, pieces} -> {pieces, nil}
        {:error, message} -> {[], message}
      end

    {:noreply,
     socket
     |> assign(
       picker_open: true,
       picker_query: "",
       picker_pieces: pieces,
       picker_results: PoemReferences.search(pieces, "", current_id: socket.assigns.piece.id),
       picker_selected: nil,
       picker_problem: problem,
       writing_menu_open: false
     )
     |> push_event("room-focus", %{id: "poem-picker-query", clear_return: true})}
  end

  def handle_event("search_poems", %{"poem" => %{"query" => query}}, socket) do
    {:noreply,
     assign(socket,
       picker_query: query,
       picker_results:
         PoemReferences.search(socket.assigns.picker_pieces, query,
           current_id: socket.assigns.piece.id
         )
     )}
  end

  def handle_event("preview_poem", %{"id" => id}, socket) do
    selected = Enum.find(socket.assigns.picker_pieces, &(&1.id == id))

    with %{relative_path: path} <- selected,
         {:ok, sources} <-
           Still.Writing.Files.reference_sources(socket.assigns.location, [%{id: id, path: path}]),
         {:ok, current} <- sources[{:id, id}] do
      {:noreply, assign(socket, picker_selected: current, picker_problem: nil)}
    else
      _ ->
        {:noreply,
         assign(socket,
           picker_selected: nil,
           picker_problem:
             "This poem is unavailable. Close and reopen the picker to refresh its files."
         )}
    end
  end

  def handle_event("insert_poem", _, %{assigns: %{picker_selected: selected}} = socket)
      when not is_nil(selected) do
    reference = %{id: selected.id, path: selected.relative_path}

    with false <- selected.id == socket.assigns.piece.id,
         {:ok, sources} <-
           Still.Writing.Files.reference_sources(socket.assigns.location, [reference]),
         {:ok, source} <- sources[{:id, selected.id}] do
      {:noreply,
       socket
       |> assign(picker_open: false, picker_pieces: [], picker_selected: nil)
       |> push_event("insert-poem-reference", %{marker: PoemReferences.marker(source)})}
    else
      _ ->
        {:noreply,
         assign(socket,
           picker_problem: "This poem is unavailable. Refresh the picker and try again."
         )}
    end
  end

  def handle_event("close_poem_picker", _, socket) do
    {:noreply,
     socket
     |> assign(picker_open: false, picker_pieces: [], picker_selected: nil)
     |> push_event("room-focus", %{id: "file-writing-body", clear_return: true})}
  end

  def handle_event("refresh_linked_poems", _, socket) do
    body =
      if socket.assigns.editing, do: socket.assigns.draft.body, else: socket.assigns.piece.body

    {:noreply, put_references(socket, body, refresh: true, reconcile: true)}
  end

  def handle_event(
        "echo_attention",
        %{"id" => id, "body" => body, "start" => first, "end" => last},
        socket
      ) do
    piece = socket.assigns.piece

    if socket.assigns.editing && piece && id == piece.id do
      case Attention.locate(body, first, last) do
        {:ok, focus} ->
          {:noreply,
           socket
           |> assign(
             echo_attention: %{body: body, focus: focus},
             field_transition: nil,
             field_waiting: []
           )
           |> settle(socket.assigns.draft.body)}

        _ ->
          {:noreply,
           socket
           |> assign(echo_attention: nil, field_transition: nil, field_waiting: [])
           |> settle(socket.assigns.draft.body)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("echo_attention", _, socket), do: {:noreply, socket}

  def handle_event("focus_passage", %{"id" => id, "line" => value}, socket) do
    piece = socket.assigns.piece

    with false <- socket.assigns.editing,
         %{id: ^id} <- piece,
         true <- is_binary(value),
         {line, ""} <- Integer.parse(value),
         true <- line != socket.assigns.listening_line,
         passage when not is_nil(passage) <-
           Enum.find(
             reading_passages(socket.assigns.linked_segments),
             &(&1.kind == :passage && &1.first_line == line)
           ) do
      previous = Enum.reject(socket.assigns.gravity_field, & &1.departing)
      field = Writing.saved_field(piece, passage.text, previous: previous)

      {:noreply,
       assign(socket,
         listening_line: line,
         gravity_field: StillWeb.Echoes.immediate(field),
         field_waiting: [],
         field_transition: nil
       )}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("focus_passage", _, socket), do: {:noreply, socket}

  def handle_event("clear_passage_focus", _, socket) do
    if socket.assigns.editing do
      {:noreply, socket}
    else
      {:noreply,
       assign(socket,
         listening_line: nil,
         gravity_field: [],
         field_waiting: [],
         field_transition: nil
       )}
    end
  end

  def handle_event("save_file", %{"writing" => attrs} = params, socket) do
    draft = draft_words(attrs, socket.assigns.piece)
    location = socket.assigns.location

    source_key =
      if is_binary(params["draft_key"]) &&
           String.starts_with?(params["draft_key"], "still:poem-draft:"),
         do: params["draft_key"],
         else: socket.assigns.draft_key

    unplaced_save? =
      is_nil(socket.assigns.piece.token) and
        (params["unplaced"] in [true, "true"] or draft.unplaced == "true")

    save =
      cond do
        params["scratch"] in [true, "true"] ->
          &Still.Writing.Files.save_to_scratch/3

        unplaced_save? && draft.destination_folder == "" ->
          &Still.Writing.Files.save_to_unplaced/3

        true ->
          &Poems.save/3
      end

    with :ok <- validate_position(draft.source_order),
         {:ok, piece} <-
           save.(
             location,
             socket.assigns.piece,
             Map.put(
               save_attrs(draft),
               :notebook_from_path,
               is_nil(socket.assigns.piece.token) and not unplaced_save?
             )
           ) do
      {socket, piece, action_problem, notice} = finish_file_action(socket, piece, params)
      socket = put_notebook_view(socket, piece)
      target_key = draft_key(location, piece)
      cursor_problem = remember(location, piece, socket.assigns.beside)
      problem = action_problem || cursor_problem

      updated =
        socket
        |> assign(
          piece: piece,
          draft: words(piece),
          dirty: false,
          client_dirty: false,
          reported_cursor: {piece.id, piece.token, false},
          problem: problem,
          notice: notice,
          draft_key: target_key
        )
        |> put_references(piece.body)
        |> push_event("file-saved", %{
          id: piece.id,
          token: piece.token,
          body: piece.body,
          title: "",
          title_line: piece.title_line,
          relative_path: piece.relative_path,
          notebook_id: piece.notebook_id,
          list_label: piece.list_label,
          source_order: piece.source_order,
          unplaced: if(Map.get(piece, :unplaced), do: "true", else: ""),
          destination_folder: "",
          source_key: source_key,
          target_key: target_key
        })

      cond do
        params["start_next"] in [true, "true"] && is_nil(problem) ->
          {:reply, %{starting_next: true},
           push_navigate(updated, to: ~p"/?after=#{piece.id}&token=#{piece.token}")}

        params["file_action"] == "place" and action_problem ->
          {:noreply, updated}

        params["return_notebook"] in [true, "true"] and updated.assigns.notebook_return ->
          {:noreply, push_navigate(updated, to: updated.assigns.notebook_return)}

        true ->
          {:noreply, finish_save(updated, piece, params["read"] in [true, "true"])}
      end
    else
      {:error, message} ->
        {:noreply,
         socket
         |> assign(
           draft: draft,
           dirty: draft != words(socket.assigns.piece),
           client_dirty: draft != words(socket.assigns.piece),
           problem: message,
           notice: nil
         )
         |> remember_editor(
           draft != words(socket.assigns.piece) or socket.assigns.recovery_waiting
         )}
    end
  end

  def handle_event("toggle_index", _, socket),
    do: {:noreply, update(socket, :notebook_sidebar_open, &(!&1))}

  def handle_event("open_piece_find", _, socket) do
    {:noreply,
     socket
     |> assign(piece_find_open: true)
     |> push_event("room-focus", %{id: "piece-find-query", scroll: true})}
  end

  def handle_event("close_piece_find", _, socket) do
    {:noreply,
     socket
     |> assign(piece_find_open: false, piece_find_query: "", piece_find_target_line: nil)
     |> push_event("room-focus", %{id: "open-piece-find"})}
  end

  def handle_event("find_in_piece", _, %{assigns: %{piece_find_open: false}} = socket),
    do: {:noreply, socket}

  def handle_event("find_in_piece", %{"piece_find" => %{"query" => query}} = params, socket) do
    query = StillWeb.PieceFind.query(query)

    target =
      if Map.has_key?(params, "_target"),
        do: nil,
        else: reading_find_target(socket.assigns.piece, socket.assigns.linked_segments, query)

    socket =
      assign(socket, piece_find_query: query, piece_find_target_line: target && elem(target, 1))

    socket =
      if target,
        do:
          push_event(socket, "room-focus", %{
            id: elem(target, 0),
            focus_id: "piece-find-query",
            scroll: true
          }),
        else: socket

    {:noreply, socket}
  end

  def handle_event("pdf_export_finished", %{"path" => path, "request_id" => request_id}, socket)
      when is_binary(path) do
    # Native completion is informative; only the authenticated endpoint publishes files.
    case socket.assigns.pdf_request do
      %{id: ^request_id, piece_id: id} when id == socket.assigns.piece.id ->
        {:noreply,
         assign(socket,
           export_notice: "PDF saved: #{path}",
           last_export: path,
           pdf_exporting?: false,
           pdf_request: nil
         )}

      %{id: ^request_id} ->
        {:noreply,
         socket
         |> assign(pdf_exporting?: false, pdf_request: nil)
         |> put_flash(:info, "PDF saved: #{path}")}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(
        "pdf_export_failed",
        %{"message" => message, "request_id" => request_id},
        socket
      )
      when is_binary(message) do
    case socket.assigns.pdf_request do
      %{id: ^request_id, piece_id: id} when id == socket.assigns.piece.id ->
        {:noreply,
         assign(socket,
           export_notice: nil,
           problem: message,
           pdf_exporting?: false,
           pdf_request: nil
         )}

      %{id: ^request_id} ->
        {:noreply,
         socket |> assign(pdf_exporting?: false, pdf_request: nil) |> put_flash(:error, message)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(event, _, socket) when event in ["pdf_export_finished", "pdf_export_failed"],
    do: {:noreply, socket}

  def handle_event("reveal_export", _, %{assigns: %{last_export: path}} = socket)
      when is_binary(path) do
    {:noreply, push_event(socket, "reveal-writing-export", %{path: path})}
  end

  def handle_event("new_file", %{"writing" => attrs}, socket) do
    draft = draft_words(attrs, socket.assigns.piece)

    if draft == words(socket.assigns.piece) do
      {:noreply, push_navigate(socket, to: ~p"/?new=1")}
    else
      {:noreply,
       assign(socket,
         draft: draft,
         dirty: true,
         notice: "Save these words before starting a new page. They are still here."
       )}
    end
  end

  def handle_event("refresh_file_folder", _, %{assigns: %{piece: %{token: nil}}} = socket) do
    location = Storage.collection_location()
    piece = %{socket.assigns.piece | scope: location.scope}

    {:noreply,
     assign(socket,
       location: location,
       save_location:
         Still.Writing.Files.save_location(location, socket.assigns.draft.relative_path),
       piece: piece,
       problem: location.error || remember(location, piece, socket.assigns.beside),
       notice: nil
     )}
  end

  def handle_event("refresh_file_folder", _, socket), do: {:noreply, socket}

  def handle_event(
        "file_editing_state",
        %{"id" => id, "token" => token, "dirty" => dirty},
        socket
      )
      when is_boolean(dirty) do
    piece = socket.assigns.piece

    if socket.assigns.editing && piece && piece.id == id && (piece.token || "") == token do
      {:noreply,
       socket
       |> assign(client_dirty: dirty, dirty: dirty)
       |> remember_editor(dirty or socket.assigns.recovery_waiting)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("file_editing_state", _, socket), do: {:noreply, socket}

  def handle_event("file_recovery_status", %{"waiting" => waiting}, socket) do
    {:noreply,
     socket
     |> assign(recovery_waiting: waiting == true)
     |> remember_editor(socket.assigns.client_dirty or waiting == true)}
  end

  def handle_event("file_recovery_unavailable", _, socket),
    do:
      {:noreply,
       assign(socket,
         recovery_problem:
           "This browser cannot keep a local recovery copy. Keep this page open and save your words to the chosen collection or copy them somewhere safe."
       )}

  def handle_event("file_recovery_available", _, socket),
    do: {:noreply, assign(socket, recovery_problem: nil)}

  def handle_event("preview_piece_placement", %{"placement" => attrs}, socket) do
    socket = assign(socket, placement_draft: attrs)

    case Still.Writing.Files.placement_preview(
           socket.assigns.location,
           socket.assigns.piece,
           placement_attrs(attrs)
         ) do
      {:ok, preview} -> {:noreply, assign(socket, placement_preview: preview)}
      {:error, message} -> {:noreply, assign(socket, placement_preview: %{error: message})}
    end
  end

  def handle_event("restore_file_local", _, socket),
    do: {:noreply, push_event(socket, "file-restore-local", %{})}

  def handle_event("keep_file", _, socket),
    do: {:noreply, push_event(socket, "file-keep-saved", %{})}

  def handle_event(
        "rename_file",
        %{"file" => %{"name" => name}},
        %{assigns: %{editing: false}} = socket
      ) do
    case Poems.rename(socket.assigns.location, socket.assigns.piece, name) do
      {:ok, piece} ->
        {:noreply,
         assign(socket, piece: piece, draft: words(piece), problem: nil, notice: "File renamed")}

      {:error, message} ->
        {:noreply, assign(socket, problem: message)}
    end
  end

  def handle_event("request_delete", _, socket),
    do: {:noreply, assign(socket, delete_confirm: true)}

  def handle_event("cancel_delete", _, socket),
    do: {:noreply, assign(socket, delete_confirm: false)}

  def handle_event("confirm_delete", _, %{assigns: %{delete_confirm: true}} = socket) do
    case Poems.trash(socket.assigns.location, socket.assigns.piece) do
      {:ok, _} ->
        case Desk.clear(socket.assigns.location, socket.assigns.piece.id) do
          :ok ->
            {:noreply,
             socket
             |> push_event("file-trashed", %{key: socket.assigns.draft_key})
             |> push_navigate(to: ~p"/writing?trash=1")}

          {:error, message} ->
            {:noreply, assign(socket, problem: "Writing moved to Trash. " <> message)}
        end

      {:error, message} ->
        {:noreply, assign(socket, problem: message, delete_confirm: false)}
    end
  end

  def handle_event("confirm_delete", _, socket), do: {:noreply, socket}

  defp finish_save(socket, piece, true),
    do:
      push_navigate(socket,
        to:
          (socket.assigns.packet_return &&
             ~p"/correspondence/packets/#{socket.assigns.packet_return.id}") ||
            socket.assigns.wander_return || socket.assigns.notebook_return ||
            ~p"/writing/#{piece.id}"
      )

  defp finish_save(%{assigns: %{wander_return: path}} = socket, piece, false)
       when is_binary(path),
       do: push_patch(socket, to: ~p"/writing/#{piece.id}/edit?from=wander", replace: true)

  defp finish_save(socket, piece, false) do
    path = socket.assigns.notebook_edit_path || ~p"/writing/#{piece.id}/edit"

    path =
      if socket.assigns.reference_return,
        do:
          path <>
            if(String.contains?(path, "?"), do: "&", else: "?") <>
            URI.encode_query(%{"reference_return" => socket.assigns.reference_return}),
        else: path

    path =
      if socket.assigns.packet_return,
        do:
          path <>
            if(String.contains?(path, "?"), do: "&", else: "?") <>
            URI.encode_query(%{"packet" => socket.assigns.packet_return.id}),
        else: path

    push_patch(socket, to: path, replace: true)
  end

  defp packet_return(location, piece, id) when is_binary(id) do
    case Correspondence.packet(location, id) do
      {:ok, %{status: "preparing"} = packet} ->
        if piece.id in packet.piece_ids or piece.id == Map.get(packet, :cover_letter_piece_id),
          do: packet

      _ ->
        nil
    end
  end

  defp packet_return(_, _, _), do: nil

  defp notebook_view(%{token: token, entry_id: id}, params)
       when is_binary(token) and is_integer(id) do
    entry = Writing.get_entry(id)
    notebook = if entry, do: Writing.notebook(Writing.geography(entry).key)

    if notebook && Enum.any?(notebook.entries, &(&1.id == id)) do
      params = Map.take(params, ~w(from notebook q earlier shown at written aside tag))

      params =
        if params["from"] in ["find", "notebook"],
          do: params,
          else: Map.put(params, "from", "notebook")

      context =
        Still.Writing.ReadingPlace.context(entry, Map.put(params, "notebook", notebook.key))

      %{
        entry: entry,
        notebook: notebook,
        context: context,
        return_path: ReadingLinks.reader(entry, context),
        edit_path: ReadingLinks.edit(entry, context)
      }
    end
  end

  defp notebook_view(_, _), do: nil

  defp put_notebook_view(socket, piece) do
    view = notebook_view(piece, socket.assigns.notebook_context)

    assign(socket,
      notebook: view && view.notebook,
      notebook_entry: view && view.entry,
      notebook_context: if(view, do: view.context, else: %{}),
      notebook_return: view && view.return_path,
      notebook_edit_path: view && view.edit_path
    )
  end

  defp finish_file_action(socket, piece, %{"file_action" => "rename", "name" => name}) do
    filename = rename_filename(name, piece.relative_path)

    case Poems.rename(socket.assigns.location, piece, filename) do
      {:ok, renamed} -> {socket, renamed, nil, "File renamed"}
      {:error, message} -> {socket, piece, message, "Saved on this Mac"}
    end
  end

  defp finish_file_action(socket, piece, %{"file_action" => "markdown"}) do
    case Exports.markdown(socket.assigns.location, piece) do
      {:ok, path} ->
        {assign(socket, export_notice: "Markdown saved: #{path}", last_export: path), piece, nil,
         "Saved on this Mac"}

      {:error, message} ->
        {socket, piece, message, "Saved on this Mac"}
    end
  end

  defp finish_file_action(
         %{assigns: %{native_exports?: true, pdf_exporting?: false}} = socket,
         piece,
         %{
           "file_action" => "pdf"
         }
       ) do
    case Exports.prepare(socket.assigns.location, piece, :pdf) do
      {:ok, prepared} ->
        request_id = Ecto.UUID.generate()

        ticket =
          Phoenix.Token.sign(StillWeb.Endpoint, "writing-pdf-export", %{
            scope: socket.assigns.location.scope,
            id: piece.id,
            source_token: prepared.source_token,
            request_id: request_id
          })

        socket =
          socket
          |> assign(
            export_notice: "Preparing PDF…",
            pdf_exporting?: true,
            pdf_request: %{id: request_id, piece_id: piece.id}
          )
          |> push_event("writing-pdf-request", %{
            ticket: ticket,
            request_id: request_id
          })

        {socket, piece, nil, "Saved on this Mac"}

      {:error, message} ->
        {socket, piece, message, "Saved on this Mac"}
    end
  end

  defp finish_file_action(socket, piece, %{"file_action" => "place"} = params) do
    attrs = placement_attrs(Map.get(params, "placement", %{}))

    case Still.Writing.Files.place(socket.assigns.location, piece, attrs) do
      {:ok, placed} ->
        {assign(socket, placement_preview: nil), placed, nil, "Placed in notebook"}

      {:error, message} ->
        {assign(socket, placement_preview: %{error: message}), piece, message,
         "Saved on this Mac"}
    end
  end

  defp finish_file_action(socket, piece, _), do: {socket, piece, nil, "Saved on this Mac"}

  defp placement_attrs(attrs) do
    %{
      section: Map.get(attrs, "section", "unplaced"),
      list_label: Map.get(attrs, "list_label", ""),
      allow_duplicate: Map.get(attrs, "allow_duplicate") in ["true", true, "on"]
    }
  end

  defp placement_options(location, %{token: token} = piece) when is_binary(token) do
    case Still.Writing.Files.placement_options(location, piece) do
      {:ok, options} -> options
      _ -> nil
    end
  end

  defp placement_options(_, _), do: nil

  defp rename_filename(name, relative) when is_binary(name) do
    name = String.trim(name)
    extension = Path.extname(relative)

    if name != "" && Path.extname(name) == "" && extension != "",
      do: name <> extension,
      else: name
  end

  defp rename_filename(_, _), do: ""

  @impl true
  def handle_info(:reader_packet_added, socket) do
    status = Correspondence.writing_status(socket.assigns.location)

    {:noreply,
     assign(socket,
       submission_focus: Map.get(status.focused, socket.assigns.piece.id, false),
       packet_placements: Map.get(status.placements, socket.assigns.piece.id, [])
     )}
  end

  def handle_info({:refresh_linked_poems, id}, socket) do
    if socket.assigns.piece && socket.assigns.piece.id == id do
      body =
        if socket.assigns.editing, do: socket.assigns.draft.body, else: socket.assigns.piece.body

      previous = Map.new(reference_markers(socket.assigns.linked_segments), &{&1.raw, &1.status})

      updated =
        socket
        |> assign(:reference_timer, nil)
        |> put_references(body, refresh: true, reconcile: false)

      newly_missing =
        Enum.any?(reference_markers(updated.assigns.linked_segments), fn ref ->
          ref.status == :unavailable && previous[ref.raw] == :available
        end)

      {:noreply,
       if(newly_missing, do: put_references(updated, body, refresh: true), else: updated)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:settle_before, id, body}, socket) do
    if socket.assigns.editing && socket.assigns.piece.id == id &&
         socket.assigns.draft.body == body do
      previous = Enum.reject(socket.assigns.gravity_field, & &1.departing)

      attention = socket.assigns.echo_attention
      focused = attention && attention.body == String.replace(body, ~r/\r\n?/, "\n")
      query = if focused, do: attention.focus.text, else: body

      field =
        Writing.gravity_field(query,
          previous: previous,
          historical_only: true,
          title: if(focused, do: nil, else: socket.assigns.draft.title),
          selection: focused && attention.focus.kind == :selection,
          list: true,
          exclude_ids:
            Writing.historical_source_ids(socket.assigns.piece) ++
              List.wrap(Map.get(socket.assigns.piece, :entry_id)) ++
              if(socket.assigns.beside, do: [socket.assigns.beside.id], else: [])
        )

      {:noreply, socket |> assign(:gravity_timer, nil) |> move_field(field, id, body)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:release_before, id, body, transition}, socket) do
    if socket.assigns.field_transition == transition && socket.assigns.piece &&
         socket.assigns.piece.id == id &&
         if(socket.assigns.editing,
           do: socket.assigns.draft.body,
           else: socket.assigns.piece.body
         ) == body do
      {:noreply,
       assign(socket,
         gravity_field: socket.assigns.field_waiting,
         field_waiting: [],
         field_transition: nil
       )}
    else
      {:noreply, socket}
    end
  end

  defp put_references(socket, body, opts \\ []) do
    parsed = PoemReferences.parse(body)
    markers = reference_markers(parsed)
    previous = reference_markers(socket.assigns.linked_segments)
    changed = Enum.map(markers, & &1.raw) != Enum.map(previous, & &1.raw)
    cached = Map.new(previous, &{&1.raw, &1})

    segments =
      cond do
        markers == [] ->
          parsed

        changed || Keyword.get(opts, :refresh, false) ->
          PoemReferences.resolve(socket.assigns.location, body,
            current_id: socket.assigns.piece.id,
            reconcile: Keyword.get(opts, :reconcile, true)
          )

        true ->
          Enum.map(parsed, fn
            %{kind: :reference} = part -> Map.merge(cached[part.raw], part)
            part -> part
          end)
      end

    timer = socket.assigns.reference_timer
    if markers == [] && timer, do: Process.cancel_timer(timer)

    timer =
      cond do
        markers == [] ->
          nil

        timer ->
          timer

        connected?(socket) ->
          Process.send_after(self(), {:refresh_linked_poems, socket.assigns.piece.id}, 3000)

        true ->
          nil
      end

    assign(socket,
      linked_segments: segments,
      reference_generation: socket.assigns.reference_generation + if(changed, do: 1, else: 0),
      reference_timer: timer
    )
  end

  defp reference_markers(segments), do: Enum.filter(segments, &(&1.kind == :reference))

  defp reading_segments(segments) do
    {values, _} =
      Enum.map_reduce(segments, 1, fn segment, line ->
        {Map.put(segment, :start_line, line),
         line + length(Regex.scan(~r/\r\n|\r|\n/, segment.raw))}
      end)

    values
  end

  defp reading_passages(segments) do
    for %{kind: :text} = segment <- reading_segments(segments),
        passage <- Attention.passages(segment.raw) do
      Map.update!(passage, :first_line, &(&1 + segment.start_line - 1))
    end
  end

  defp reference_sources(segments) do
    for %{kind: :reference, status: :available, raw: raw, source: source} <- segments,
        into: %{},
        do: {raw, source.body}
  end

  defp reference_return("/?resume_new=1" = path), do: path

  defp reference_return(path) when is_binary(path) do
    uri = URI.parse(path)

    with nil <- uri.scheme,
         nil <- uri.host,
         nil <- uri.fragment,
         [_, id] <- Regex.run(~r|\A/writing/([0-9a-f-]{36})/edit\z|, uri.path || ""),
         {:ok, _} <- Ecto.UUID.cast(id) do
      params =
        URI.decode_query(uri.query || "")
        |> Map.take(~w(from notebook q earlier shown at written aside tag))

      query = URI.encode_query(params)
      uri.path <> if(query == "", do: "", else: "?" <> query)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp reference_return(_), do: nil

  defp surrounding_path(%{token: nil}, _), do: "/?resume_new=1"
  defp surrounding_path(piece, notebook_path), do: notebook_path || ~p"/writing/#{piece.id}/edit"

  defp settle(socket, body) do
    if socket.assigns.gravity_timer, do: Process.cancel_timer(socket.assigns.gravity_timer)

    if connected?(socket) && socket.assigns.editing do
      assign(
        socket,
        :gravity_timer,
        Process.send_after(self(), {:settle_before, socket.assigns.piece.id, body}, 1100)
      )
    else
      assign(socket, :gravity_timer, nil)
    end
  end

  defp maybe_reset_field(socket, true), do: socket

  defp maybe_reset_field(socket, _),
    do: assign(socket, gravity_field: [], field_waiting: [], field_transition: nil)

  defp move_field(socket, next, id, body) do
    existing = socket.assigns.gravity_field

    next =
      next
      |> Enum.with_index()
      |> Enum.map(fn {fragment, index} ->
        old = Enum.find(existing, &(&1.entry.id == fragment.entry.id))
        Map.merge(fragment, %{departing: false, delay: if(old, do: old.delay, else: index * 900)})
      end)

    leaving = Enum.reject(existing, fn old -> Enum.any?(next, &(&1.entry.id == old.entry.id)) end)

    if leaving == [] do
      assign(socket, gravity_field: next, field_waiting: [], field_transition: nil)
    else
      transition = make_ref()

      visible =
        Enum.map(existing, fn old ->
          Enum.find(next, &(&1.entry.id == old.entry.id)) || %{old | departing: true}
        end)

      Process.send_after(self(), {:release_before, id, body, transition}, 1900)
      assign(socket, gravity_field: visible, field_waiting: next, field_transition: transition)
    end
  end

  defp words(piece) do
    %{
      body: piece.body,
      title: "",
      title_line:
        if(Map.get(piece, :title_needs_review),
          do: "",
          else: to_string(Map.get(piece, :title_line) || "")
        ),
      relative_path: Map.get(piece, :relative_path) || "",
      notebook_id: to_string(draft_notebook_id(piece) || ""),
      list_label: Map.get(piece, :list_label) || "",
      source_order: to_string(Map.get(piece, :source_order) || ""),
      unplaced: if(Map.get(piece, :unplaced), do: "true", else: ""),
      destination_folder: Map.get(piece, :destination_folder) || ""
    }
  end

  defp draft_notebook_id(piece) do
    case {Map.get(piece, :notebook_id), Map.get(piece, :token)} do
      {id, _token} when is_integer(id) ->
        id

      {_, nil} when is_map_key(piece, :destination_folder) ->
        nil

      {_, nil} ->
        case Writing.current_notebook() do
          %{id: id} -> id
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp notebook_label(id, notebooks) do
    case Enum.find(notebooks || [], &(to_string(Map.get(&1, :id) || "") == to_string(id))) do
      nil -> "Notebook"
      notebook -> Map.get(notebook, :label) || Map.get(notebook, :key) || "Notebook"
    end
  end

  defp draft_save_location(location, %{destination_folder: folder, relative_path: ""})
       when is_binary(folder) and folder != "",
       do: Still.Writing.Files.continuation_location(location, folder)

  defp draft_save_location(location, %{unplaced: "true"} = draft),
    do: Still.Writing.Files.unplaced_location(location, draft.notebook_id)

  defp draft_save_location(location, %{relative_path: path}) when path not in [nil, ""],
    do: Still.Writing.Files.save_location(location, path)

  defp draft_save_location(location, draft),
    do: Still.Writing.Files.notebook_save_location(location, draft.notebook_id)

  defp save_destination(%{notebook: notebook, section: section, number: number}) do
    if notebook do
      "#{notebook} · #{section || "Notebook"} · " <>
        if(number, do: "Next List #{number}", else: "Unnumbered")
    else
      "No notebook · Unnumbered"
    end
  end

  defp placement_label(%{unplaced: true}, options), do: options.next_label
  defp placement_label(piece, _options), do: piece.list_label || ""

  defp numbered_notebook?(id, notebooks) do
    case Enum.find(notebooks || [], &(to_string(Map.get(&1, :id) || "") == to_string(id))) do
      %{numbered: true} -> true
      _ -> false
    end
  end

  defp validate_position(value) do
    position = integer_or_nil(value)

    if value in [nil, ""] or
         (is_integer(position) and position >= 0 and position <= 9_223_372_036_854_775_807),
       do: :ok,
       else: {:error, "Enter a whole number of zero or more for the notebook position."}
  end

  defp save_attrs(draft) do
    %{
      body: draft.body,
      title_line: integer_or_nil(draft.title_line),
      relative_path: blank_nil(draft.relative_path),
      notebook_id: integer_or_nil(draft.notebook_id),
      list_label: blank_nil(draft.list_label),
      source_order: integer_or_nil(draft.source_order),
      destination_folder: blank_nil(draft.destination_folder)
    }
  end

  defp blank_nil(""), do: nil
  defp blank_nil(value), do: value

  defp integer_or_nil(value) when is_integer(value), do: value

  defp integer_or_nil(value) when is_binary(value) do
    case Integer.parse(value) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp integer_or_nil(_), do: nil

  defp draft_words(attrs, piece) do
    body = Map.get(attrs, "body", piece.body)

    body =
      if is_binary(body) && String.replace(piece.body, ~r/\r\n?/, "\n") == body,
        do: piece.body,
        else: body

    draft =
      Map.merge(words(piece), %{
        body: body,
        title: "",
        title_line: Map.get(attrs, "title_line", Map.get(words(piece), :title_line, "")),
        relative_path: Map.get(attrs, "relative_path", Map.get(words(piece), :relative_path, "")),
        notebook_id: Map.get(attrs, "notebook_id", Map.get(words(piece), :notebook_id, "")),
        list_label: Map.get(attrs, "list_label", Map.get(words(piece), :list_label, "")),
        source_order: Map.get(attrs, "source_order", Map.get(words(piece), :source_order, "")),
        unplaced: Map.get(attrs, "unplaced", Map.get(words(piece), :unplaced, "")),
        destination_folder:
          Map.get(attrs, "destination_folder", Map.get(words(piece), :destination_folder, ""))
      })

    if is_nil(piece.token) && draft.unplaced != words(piece).unplaced,
      do: %{draft | destination_folder: ""},
      else: draft
  end

  defp draft_key(location, %{token: nil}), do: "still:poem-draft:#{location.draft_scope}:new"
  defp draft_key(location, piece), do: "still:poem-draft:#{location.scope}:#{piece.id}"

  defp date(value) do
    case DateTime.from_iso8601(value) do
      {:ok, time, _} -> Calendar.strftime(time, "%B %d, %Y · %H:%M UTC")
      _ -> value
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      reader_origin={if @piece && !@editing, do: %{saved: @piece.id}, else: %{}}
      flash={@flash}
      active={if @notebook, do: "notebooks", else: if(@editing, do: "write", else: "saved")}
      room_color={@room_color}
      light_open={@light_open}
      room_letters={@room_letters}
      letters_open={@letters_open}
      writing_controls={@editing}
      writing_menu_open={@writing_menu_open}
      writing_picker_open={@picker_open}
      file_exports
      room_width={@room_width}
      width_open={@width_open}
      landscape_open={@landscape_open}
      places={@places}
      place={@place}
    >
      <:writing_menu>
        <p :if={@problem} id="writing-menu-problem" class="file-note" role="alert">{@problem}</p>
        <footer class="writing-footer file-writing-footer">
          <StillWeb.CopyText.copy_text
            id="copy-file-edit"
            body={@piece.body}
            title={Poems.explicit_title(@piece)}
            title_source={Map.get(@piece, :title_source) || "first_line"}
            title_in_body
            editing
            body_selector="#file-writing-body"
            reference_sources={reference_sources(@linked_segments)}
          />
          <span
            id="file-save-status"
            role="status"
            class="save-message"
            data-dirty={to_string(@dirty == true)}
          >{cond do
            @notice -> @notice
            @dirty -> "Local draft · Save keeps these changes"
            @piece.token -> "Saved on this Mac"
            true -> "Local draft · not saved as a file"
          end}</span>
          <span class="save-destination">
            {cond do
              @piece.token -> @piece.relative_path
              @draft.relative_path not in [nil, ""] -> @draft.relative_path
              @unplaced_requested? -> notebook_label(@draft.notebook_id, @notebooks) <> " · Unplaced"
              true -> save_destination(@save_location)
            end}
          </span>
          <div class="footer-actions">
            <.link :if={@reference_return} navigate={@reference_return} class="quiet-link">Back to surrounding writing</.link>
            <.link
              :if={@wander_return}
              id="back-to-wander"
              navigate={@wander_return}
              class="quiet-link"
            >Back to Wander</.link>
            <button form="file-writing-form" id="save-file" type="submit" class="quiet-link">{if @submitted &&
                                                                                                   @dirty,
                                                                                                 do:
                                                                                                   "Save new version",
                                                                                                 else:
                                                                                                   "Save"}</button>
            <button form="file-writing-form" id="new-file" type="button" class="quiet-link">New</button>
            <button
              form="file-writing-form"
              id="save-start-next"
              type="submit"
              name="start_next"
              value="true"
              class="quiet-link"
            >Save &amp; start next</button>
            <button
              :if={is_nil(@piece.token)}
              form="file-writing-form"
              id="save-scratch"
              type="submit"
              name="scratch"
              value="true"
              class="quiet-link"
            >Save to scratch</button>
            <button
              :if={is_nil(@piece.token) && numbered_notebook?(@draft.notebook_id, @notebooks)}
              form="file-writing-form"
              id="save-unplaced"
              type="submit"
              name="unplaced"
              value="true"
              class="quiet-link"
            >Save to Unplaced</button>
            <.link id="open-saved-writing" navigate={~p"/writing"} class="quiet-link">Saved writing</.link>
            <button
              :if={@piece.token}
              form="file-writing-form"
              id="read-file"
              type="submit"
              name="read"
              value="true"
              class="quiet-link"
            >{cond do
              @packet_return -> "Save & return to packet"
              @wander_return -> "Save & return to Wander"
              @notebook_return -> "Save & return to notebook"
              true -> "Read"
            end}</button>
          </div>
        </footer>
        <section class="writing-file-actions" aria-label="File name and exports">
          <h3 class="section-whisper">File &amp; collection</h3>
          <p :if={@piece.token && Map.get(@piece, :unplaced, false)} class="file-note">
            {notebook_label(@draft.notebook_id, @notebooks)} · Unplaced · Not yet numbered
          </p>
          <div :if={is_nil(@piece.token) && numbered_notebook?(@draft.notebook_id, @notebooks)}>
            <label for="new-writing-destination">Save this writing as</label>
            <select id="new-writing-destination" form="file-writing-form" name="writing[unplaced]">
              <option value="" selected={@draft.unplaced != "true"}>Next numbered List</option>
              <option value="true" selected={@draft.unplaced == "true"}>
                Unplaced · Not yet numbered
              </option>
            </select>
          </div>
          <p
            :if={is_nil(@piece.token) && numbered_notebook?(@draft.notebook_id, @notebooks)}
            id="unplaced-save-destination"
            class="file-note"
          >
            <%= if @unplaced_requested? do %>
              Save: {notebook_label(@draft.notebook_id, @notebooks)} · Unplaced · Not yet numbered
            <% else %>
              Save: {save_destination(@save_location)}
            <% end %>
          </p>
          <p :if={is_nil(@piece.token) && @draft.notebook_id == ""} class="file-note">
            Saving normally uses {save_destination(@save_location)}. Choose a notebook to save into Unplaced.
          </p>
          <details
            :if={@piece.token && @placement_options}
            id="place-piece-details"
            class="file-location"
            phx-mounted={JS.ignore_attributes(["open"])}
          >
            <summary>Place in notebook…</summary>
            <.form for={%{}} as={:placement} id="placement-form" phx-change="preview_piece_placement">
              <label for="placement-section">Notebook section</label>
              <select id="placement-section" name="placement[section]">
                <option value="unplaced" selected={@placement_draft["section"] == "unplaced"}>
                  Unplaced · Not yet numbered
                </option>
                <option
                  :for={section <- @placement_options.sections}
                  value={section.key}
                  selected={@placement_draft["section"] == section.key}
                >
                  {section.label}
                </option>
              </select>
              <label for="placement-list-label">List number</label>
              <input
                id="placement-list-label"
                name="placement[list_label]"
                value={@placement_draft["list_label"]}
                autocomplete="off"
              />
              <p class="file-note">
                Choose a numbered section to use this number. The next number is only a suggestion; gaps, 55a, or 12.1 are fine. Other Lists keep their numbers.
              </p>
              <p
                :if={@placement_preview && Map.get(@placement_preview, :error)}
                class="file-note"
                role="alert"
              >
                {Map.get(@placement_preview, :error)}
              </p>
              <div
                :if={@placement_preview && !Map.get(@placement_preview, :error)}
                id="placement-preview"
                class="file-note"
                role="status"
              >
                Destination: <strong>{@placement_options.notebook}</strong>
                · {@placement_preview.section}
                <span :if={@placement_preview.list_label}> · List {@placement_preview.list_label}</span>
                <br />Path: <code>{@placement_preview.relative_path}</code>
              </div>
              <div
                :if={@placement_preview && Map.get(@placement_preview, :duplicates, []) != []}
                id="placement-duplicates"
                class="file-note"
                role="alert"
              >
                <p>This label is already used. Confirm to keep the same number:</p>
                <ul>
                  <li :for={duplicate <- @placement_preview.duplicates}>
                    {duplicate.title} · <code>{duplicate.relative_path}</code>
                  </li>
                </ul>
                <label><input
                  id="placement-allow-duplicate"
                  type="checkbox"
                  name="placement[allow_duplicate]"
                  value="true"
                /> Keep this same label</label>
              </div>
              <button
                id="place-piece"
                type="button"
                class="quiet-link"
                phx-click={
                  JS.dispatch("still:file-action",
                    to: "#file-writing-body",
                    detail: %{action: "place"}
                  )
                }
              >Save words &amp; place</button>
            </.form>
          </details>
          <.form
            for={%{}}
            id="rename-menu-form"
            phx-submit={
              JS.dispatch("still:file-action", to: "#file-writing-body", detail: %{action: "rename"})
            }
          >
            <label for="rename-menu-name">File name</label>
            <div class="writing-rename-row">
              <input
                id="rename-menu-name"
                name="file_name"
                value={menu_filename(@piece, @save_location, @draft.body)}
                autocomplete="off"
                required
              />
              <button id="rename-menu-file" type="submit" class="quiet-link">Save &amp; rename</button>
            </div>
          </.form>
          <p class="file-note">
            The file stays in its current folder. Its earlier words and links stay with it.
          </p>
          <div class="writing-export-actions">
            <button
              id="export-writing-markdown"
              type="button"
              class="quiet-link"
              phx-click={
                JS.dispatch("still:file-action",
                  to: "#file-writing-body",
                  detail: %{action: "markdown"}
                )
              }
            >Save as Markdown</button>
            <button
              :if={@native_exports?}
              id="export-writing-pdf"
              type="button"
              disabled={@pdf_exporting?}
              class="quiet-link"
              phx-click={
                JS.dispatch("still:file-action", to: "#file-writing-body", detail: %{action: "pdf"})
              }
            >Save as PDF</button>
          </div>
          <p class="file-note">
            Saves your text file, then exports the full words to a separate folder beside your writing collection.
          </p>
          <p :if={@export_notice} id="writing-export-notice" role="status" class="file-note">
            {@export_notice}
          </p>
          <button
            :if={@last_export && @native_exports?}
            type="button"
            phx-click="reveal_export"
            class="quiet-link"
          >Show export in Finder</button>
        </section>
        <button id="insert-poem" type="button" data-insert-poem class="quiet-link">Insert poem…</button>
        <button
          :if={reference_markers(@linked_segments) != []}
          type="button"
          phx-click="refresh_linked_poems"
          class="quiet-link"
        >Refresh linked poems</button>
        <details
          id="file-page-details"
          class="file-location file-writing-details"
          phx-mounted={JS.ignore_attributes(["open"])}
        >
          <summary>Save location &amp; file name</summary>
          <p :if={is_nil(@piece.token)} id="next-list-destination" class="file-note">
            <%= if @unplaced_requested? do %>
              <strong>{@save_location.notebook}</strong> · Unplaced · Not yet numbered
            <% else %>
              <%= if @save_location.notebook do %>
                <strong>{@save_location.notebook}</strong> → {@save_location.section}
                <span :if={@save_location.number}> · Next List <strong>{@save_location.number}</strong></span>
                <span :if={!@save_location.number}> · Unnumbered</span>
              <% else %>
                No notebook · Unnumbered
              <% end %>
            <% end %>
          </p>
          <p id="file-save-destination" class="file-note">
            Inside <code>{@location.folder || "No writing folder chosen"}</code>
          </p>
          <label for="file-relative-path">File path</label>
          <input
            form="file-writing-form"
            id="file-relative-path"
            name="writing[relative_path]"
            value={@draft.relative_path}
            placeholder={Still.Writing.Files.proposed_path(@save_location, @draft.body)}
            autocomplete="off"
            phx-debounce="400"
            readonly={not is_nil(@piece.token)}
          />
          <p :if={is_nil(@piece.token)} class="file-note">
            Leave blank to use the proposed name above. Change the path to save in another folder.
            The next List number is confirmed when you save.
          </p>
          <p :if={@piece.token} class="file-note">
            Move this file in Finder to change its notebook, then reopen it in Still.
          </p>
          <input
            form="file-writing-form"
            id="file-title-line"
            type="hidden"
            name="writing[title_line]"
            value={@draft.title_line}
          />
          <input
            :if={@piece.token || !numbered_notebook?(@draft.notebook_id, @notebooks)}
            form="file-writing-form"
            type="hidden"
            name="writing[unplaced]"
            value={@draft.unplaced}
          />
          <input
            form="file-writing-form"
            type="hidden"
            name="writing[notebook_id]"
            value={@draft.notebook_id}
          />
          <input
            form="file-writing-form"
            type="hidden"
            name="writing[list_label]"
            value={@draft.list_label}
          />
          <input
            form="file-writing-form"
            type="hidden"
            name="writing[source_order]"
            value={@draft.source_order}
          />
          <input
            form="file-writing-form"
            type="hidden"
            name="writing[destination_folder]"
            value={@draft.destination_folder}
          />
          <.link navigate={~p"/storage"} class="quiet-link">Storage &amp; Backups</.link>
          <button
            :if={is_nil(@piece.token)}
            form="file-writing-form"
            id="refresh-file-folder"
            type="button"
            phx-click="refresh_file_folder"
            class="quiet-link"
          >Refresh folder choice</button>
        </details>
        <.submission_mark
          :if={@piece.token}
          marked={@submission_focus}
          piece_id={@piece.id}
          submitted={@submitted}
          placements={@packet_placements}
        />
        <p :if={!@location.configured} id="file-local-only" class="file-note file-storage-note">
          This page is kept only in this browser or Mac profile.
          <.link navigate={~p"/storage"}>Choose a collection folder</.link>
          before saving it as a file.
        </p>
        <p :if={@location.error && @location.error != @problem} class="file-note" role="alert">
          {@location.error}
        </p>
      </:writing_menu>
      <:writing_overlay>
        <div
          :if={@picker_open}
          class="poem-picker-backdrop"
          phx-click="close_poem_picker"
          aria-hidden="true"
        >
        </div>
        <.focus_wrap
          :if={@picker_open}
          id="poem-picker"
          class="poem-picker"
          role="dialog"
          aria-modal="true"
          aria-labelledby="poem-picker-heading"
          phx-window-keydown="close_poem_picker"
          phx-key="Escape"
        >
          <header class="writing-menu-heading">
            <h2 id="poem-picker-heading">Insert poem</h2>
            <button type="button" phx-click="close_poem_picker" class="quiet-link">Cancel</button>
          </header>
          <p class="file-note">
            A live passage from its original text file. Your surrounding writing keeps a reference.
          </p>
          <.form
            for={%{}}
            as={:poem}
            id="poem-picker-search"
            phx-change="search_poems"
            phx-submit="search_poems"
          >
            <label for="poem-picker-query" class="sr-only">Find a poem by words, name, or file path</label>
            <input
              id="poem-picker-query"
              type="search"
              name="poem[query]"
              value={@picker_query}
              placeholder="Find a poem by words, name, or file path"
              phx-debounce="150"
              autocomplete="off"
            />
          </.form>
          <p :if={@picker_problem} role="alert" class="file-note">{@picker_problem}</p>
          <div class="poem-picker-columns">
            <div class="poem-picker-results" aria-label="Matching poems">
              <p :if={@picker_results == []} class="file-note">
                No matching poems in this writing folder.
              </p>
              <button
                :for={result <- @picker_results}
                id={"poem-choice-#{result.id}"}
                type="button"
                class={"poem-choice #{if @picker_selected && @picker_selected.id == result.id, do: "poem-choice-selected"}"}
                phx-click="preview_poem"
                phx-value-id={result.id}
                aria-pressed={to_string(@picker_selected != nil && @picker_selected.id == result.id)}
              >
                <span class="poem-choice-title">{result.title}</span>
                <span class="poem-choice-path">{result.path}</span>
                <span class="poem-choice-preview">{result.preview}</span>
              </button>
            </div>
            <section class="poem-picker-preview" aria-label="Poem preview">
              <%= if @picker_selected do %>
                <div class="poem-insert-words">{@picker_selected.body}</div>
                <button
                  id="confirm-insert-poem"
                  type="button"
                  phx-click="insert_poem"
                  class="quiet-link"
                >Insert this poem</button>
              <% else %>
                <p class="file-note">Choose a poem to read it here before inserting.</p>
              <% end %>
            </section>
          </div>
        </.focus_wrap>
      </:writing_overlay>
      <div :if={is_nil(@piece)} class="writing-room">
        <p id="file-problem" role="alert" class="file-note">{@problem}</p>
        <p class="file-note">Your files and recovery copies have been left in place.</p>
        <.link navigate={~p"/storage"} class="quiet-link">Storage &amp; Backups</.link>
        <.link navigate={~p"/writing"} class="quiet-link">Saved writing</.link>
        <.link navigate={~p"/?new=1"} class="quiet-link">A blank page</.link>
      </div>
      <div
        :if={@piece && @editing}
        id="writing-editor"
        data-surface={if @notebook, do: "notebook", else: "writing"}
        class={
          if @notebook,
            do:
              "notebook-reader notebook-editing #{if @notebook_sidebar_open, do: "index-open", else: "index-closed"}",
            else: ""
        }
      >
        <button
          :if={@notebook}
          type="button"
          phx-click="toggle_index"
          class="notebook-index-toggle quiet-link"
          aria-expanded={to_string(@notebook_sidebar_open)}
          aria-controls="notebook-sidebar"
        >Notebook index</button>
        <StillWeb.NotebookIndex.sidebar
          :if={@notebook}
          notebook={@notebook}
          entry_id={@piece.entry_id}
          context={@notebook_context}
        />
        <article
          id="writing-editor-content"
          class={if @notebook, do: "notebook-editor-content", else: ""}
        >
          <nav
            :if={@packet_return}
            class="notebook-toolbar notebook-edit-toolbar packet-edit-toolbar"
            aria-label="Editing for packet"
          >
            <.link
              id="back-to-packet"
              navigate={~p"/correspondence/packets/#{@packet_return.id}"}
              class="quiet-link"
            >Back to packet</.link>
            <span class="reader-reference">{@packet_return.title}</span>
            <button
              id="save-return-packet"
              form="file-writing-form"
              type="submit"
              name="read"
              value="true"
              class="quiet-link"
            >Save &amp; return to packet</button>
          </nav>
          <nav
            :if={@notebook && !@packet_return}
            class="notebook-toolbar notebook-edit-toolbar"
            aria-label="Editing in notebook"
          >
            <.link id="back-to-notebook" navigate={@notebook_return} class="quiet-link">Back to notebook</.link>
            <span class="reader-reference">Editing {Writing.reference_label(@notebook_entry)}</span>
            <button
              id="save-return-notebook"
              form="file-writing-form"
              type="submit"
              name="read"
              value="true"
              class="quiet-link"
            >Save &amp; return to notebook</button>
          </nav>
          <div id="file-writing-room" class="writing-room file-now">
            <h1 class="sr-only">
              {if @notebook, do: "Edit in " <> @notebook.label, else: "Write now"}
            </h1>
            <div class="room-intro">
              <span class="room-line" aria-hidden="true"></span><span>{if @beside,
                do: "Alongside these words",
                else: if(@notebook, do: "Edit this piece", else: "Write")}</span>
              <span
                :if={is_nil(@piece.token) && @draft.destination_folder != ""}
                id="continuing-writing"
              >
                {if @draft.unplaced == "true",
                  do: "#{@save_location.notebook} · Unplaced · Not yet numbered",
                  else: save_destination(@save_location)}
              </span>
            </div>
            <p :if={@submitted} id="submitted-writing-note" class="file-note" role="status">
              This piece has been sent. Saving edits creates a new version. The exact words sent are kept in <.link navigate={
                ~p"/correspondence/writing/#{@piece.id}"
              }>Correspondence</.link>.
            </p>
            <p :if={@problem} id="file-problem" role="alert" class="file-note">{@problem}</p>
            <p :if={@recovery_problem} id="file-recovery-problem" role="alert" class="file-note">
              {@recovery_problem}
            </p>
            <aside :if={@recovery_waiting} id="file-recovery" class="recovery-note">
              <p>
                A local recovery copy is waiting. Bringing it back changes this page; Save updates the file.
              </p>
              <div class="recovery-actions">
                <button id="restore-file-local" phx-click="restore_file_local">Bring it back</button>
                <button
                  id="keep-file"
                  phx-click="keep_file"
                  data-confirm="Discard this local recovery copy? The saved file stays unchanged."
                >Keep the file version</button>
              </div>
            </aside>
            <.form
              for={%{}}
              as={:writing}
              id="file-writing-form"
              phx-change="writing_changed"
              phx-submit="save_file"
              class="editor-form"
              data-authoritative={to_string(@piece.token != nil)}
              data-unsaved={to_string(@dirty)}
              data-save-blocked={to_string(@problem != nil)}
              data-recovery-safe="false"
              phx-mounted={JS.ignore_attributes(["data-unsaved", "data-recovery-safe", "inert"])}
            >
              <div id={"file-writing-focus-#{@piece.id}"} phx-hook="WritingFocus">
                <div
                  id={"file-fields-#{@piece.id}"}
                  phx-hook="LinkedWriting"
                  class="file-page"
                  phx-mounted={JS.ignore_attributes(["data-linked-ready"])}
                >
                  <div
                    id={"file-canonical-#{@piece.id}"}
                    phx-update="ignore"
                    class="file-canonical-fields"
                  >
                    <input id="file-writing-title" name="writing[title]" type="hidden" value="" />
                    <label for="file-writing-body" class="sr-only">Writing</label>
                    <textarea
                      id="file-writing-body"
                      name="writing[body]"
                      class="writing-input file-editor"
                      aria-describedby="file-keyboard-hint"
                      phx-hook="FileRecovery"
                      data-draft-key={@draft_key}
                      data-persisted={Jason.encode!(words(@piece))}
                      data-base-token={@piece.token || ""}
                      data-resume-active={to_string(@resume_active)}
                      data-document-id={@piece.id}
                      spellcheck="true"
                      autocapitalize="off"
                      autocorrect="off"
                      wrap="soft"
                      placeholder="Begin anywhere."
                      autofocus
                      phx-debounce="700"
                    >{"\n" <> @draft.body}</textarea>
                  </div>
                  <div
                    data-linked-passages
                    data-markers={
                      Jason.encode!(Enum.map(reference_markers(@linked_segments), & &1.raw))
                    }
                    data-generation={@reference_generation}
                    hidden
                  >
                    <%= for {segment, index} <- Enum.with_index(@linked_segments) do %>
                      <%= if segment.kind == :text do %>
                        <div
                          id={"writing-stretch-#{@piece.id}-#{@reference_generation}-#{index}"}
                          data-writing-part="text"
                          phx-update="ignore"
                        >
                          <label for={"writing-stretch-input-#{index}"} class="sr-only">Writing passage {div(
                            index,
                            2
                          ) + 1}</label>
                          <textarea
                            id={"writing-stretch-input-#{index}"}
                            class="writing-input file-editor writing-stretch"
                            data-writing-segment
                            spellcheck="true"
                            autocorrect="off"
                            autocapitalize="off"
                            wrap="soft"
                            aria-describedby="file-keyboard-hint"
                            placeholder={
                              if index == 0, do: "Begin anywhere.", else: "Continue writing…"
                            }
                          >{"\n" <> segment.raw}</textarea>
                        </div>
                      <% else %>
                        <StillWeb.PoemReference.passage
                          segment={segment}
                          editing
                          return_to={surrounding_path(@piece, @notebook_edit_path)}
                        />
                      <% end %>
                    <% end %>
                  </div>
                </div>
              </div>

              <p id="file-keyboard-hint" class="sr-only">
                Tab indents. Shift+Tab removes an indent. Enter continues indentation, returning to the margin after two indented lines. Shift+Enter keeps the indentation. Escape leaves the editor for the page controls. Command or Control+S saves; Command or Control+Enter saves and reads. Command or Control+Shift+Enter saves and starts the next page.
              </p>
            </.form>

            <aside :if={@beside} class="beside-room">
              <p class="section-whisper">Written beside</p><.link
                navigate={~p"/w/#{@beside.id}?read=1"}
                class="beside-title"
              >{Writing.opening(@beside)}</.link>
            </aside>
          </div>
        </article>
        <aside
          :if={@notebook}
          id="notebook-echoes"
          class="notebook-echoes"
          aria-label="Echoes beside this page"
        >
          <StillWeb.Echoes.field fragments={@gravity_field} />
        </aside>
      </div>
      <StillWeb.Echoes.field :if={@piece && @editing && !@notebook} fragments={@gravity_field} />
      <article :if={@piece && !@editing} class="reading-room file-reading">
        <h1 class="sr-only">Saved writing</h1>
        <.live_component
          :if={@location.available && Still.Correspondence.ReaderPackets.supported?(@piece)}
          module={StillWeb.ReaderPacket}
          id="reader-packet"
          location={@location}
          source={@piece}
        />
        <StillWeb.PieceFind.panel
          open={@piece_find_open}
          query={@piece_find_query}
          matches={
            StillWeb.PieceFind.match_count(
              reading_find_text(@piece, @linked_segments),
              @piece_find_query
            )
          }
        />
        <div id="file-text" class="file-lines">
          <StillWeb.Echoes.reading
            :if={reference_markers(@linked_segments) == []}
            body={@piece.body}
            query={@piece_find_query}
            target_line={@piece_find_target_line}
            document_id={@piece.id}
            id_prefix="file-passage"
            active_line={@listening_line}
          />
          <div :if={reference_markers(@linked_segments) != []} class="linked-reading">
            <%= for {segment, index} <- Enum.with_index(reading_segments(@linked_segments)) do %>
              <%= if segment.kind == :text do %>
                <StillWeb.Echoes.reading
                  body={segment.raw}
                  query={@piece_find_query}
                  target_line={@piece_find_target_line}
                  document_id={@piece.id}
                  id_prefix={"linked-passage-#{index}"}
                  active_line={@listening_line}
                  start_line={segment.start_line}
                />
              <% else %>
                <StillWeb.PoemReference.passage
                  segment={segment}
                  id={"linked-poem-#{index}"}
                  query={@piece_find_query}
                  return_to={surrounding_path(@piece, @notebook_edit_path)}
                />
              <% end %>
            <% end %>
          </div>
        </div>
        <StillWeb.Echoes.field :if={@listening_line} fragments={@gravity_field} responsive />
        <p :if={@piece.body == ""} id="file-empty" class="file-note">An empty page, kept here.</p>
        <.submission_mark
          marked={@submission_focus}
          piece_id={@piece.id}
          submitted={@submitted}
          placements={@packet_placements}
        />
        <div class="file-reading-actions">
          <.set_aside_mark
            :if={assigns[:entry]}
            entry={assigns[:entry]}
            change={assigns[:set_aside_change]}
            tag_change={assigns[:tag_change]}
          />
          <button
            :if={@location.available && Still.Correspondence.ReaderPackets.supported?(@piece)}
            id="add-to-packet-bottom"
            type="button"
            class="quiet-link"
            aria-haspopup="dialog"
            phx-click={JS.push_focus() |> JS.push("open", target: "#reader-packet")}
          >Add to packet…</button>
          <StillWeb.CopyText.copy_text
            id="copy-file-reading"
            body={@piece.body}
            title={@piece.title}
            title_source={Map.get(@piece, :title_source) || "first_line"}
            title_in_body
            reference_sources={reference_sources(@linked_segments)}
          />
          <.link id="edit-file" navigate={~p"/writing/#{@piece.id}/edit"} class="quiet-link">Edit</.link>
          <.link navigate={~p"/writing"} class="quiet-link">Saved writing</.link>
          <button id="delete-file" phx-click="request_delete" class="quiet-link">Delete</button>
        </div>
        <aside
          :if={@reading_echo && !@listening_line}
          id="reading-company"
          class="drift-room"
          aria-label="Earlier words"
        >
          <p class="section-whisper">In the company of earlier words</p>
          <div class="echo-door">
            <span class="echo-phrase">{@reading_echo.line}</span>
            <.link navigate={~p"/w/#{@reading_echo.entry.id}?read=1"} class="door-title">
              {Writing.opening(@reading_echo.entry)}
            </.link>
          </div>
        </aside>
        <section
          :if={@delete_confirm}
          id="delete-confirmation"
          class="recovery-note"
          role="alertdialog"
          aria-label="Move writing to Trash?"
          aria-describedby="delete-confirmation-description"
          phx-mounted={JS.focus(to: "#cancel-delete-file")}
        >
          <p id="delete-confirmation-description">
            Move this writing to Trash? Its earlier words will stay with it, and you can restore it.
          </p>
          <button id="confirm-delete-file" phx-click="confirm_delete" class="quiet-link">Move to Trash</button>
          <button
            id="cancel-delete-file"
            phx-click={JS.push("cancel_delete") |> JS.focus(to: "#delete-file")}
            class="quiet-link"
          >Cancel</button>
        </section>
        <p :if={@problem} id="file-problem" class="file-note" role="alert">{@problem}</p>
        <details id="file-title-meaning" class="file-location">
          <summary>Text file and title meaning</summary><code>{@piece.path}</code>
          <.form for={%{}} as={:file} id="rename-file-form" phx-submit="rename_file">
            <label for="rename-file-name">File name</label>
            <input
              id="rename-file-name"
              name="file[name]"
              value={Path.basename(@piece.relative_path)}
              required
            />
            <button id="rename-file" type="submit" class="quiet-link">Rename file</button>
            <p>
              The name changes within this folder. Your words, List number, and earlier versions stay with it.
            </p>
          </.form>
          <p :if={@notice} role="status">{@notice}</p>
          <p :if={@piece.title_line && !@piece.title_needs_review}>
            Line {@piece.title_line} in the text is marked as its title. The line remains in the writing.
          </p>
          <p :if={@piece.title_line && @piece.title_needs_review}>
            The text at line {@piece.title_line} changed outside Still. Review the line number and save its title meaning again.
          </p>
          <p :if={!@piece.title_line}>No line is marked as the title.</p>
          <p :if={@piece.historical_source} id="historical-writing-source">
            {historical_source_label(@piece.historical_source)}. The original is preserved separately.
          </p>
        </details>
        <section :if={@revisions != []} id="file-revisions" class="file-history">
          <h2>Earlier words</h2>
          <details :for={revision <- @revisions} id={"file-revision-#{revision.id}"}>
            <summary>{date(revision.created_at)}</summary>
            <div class="file-lines">{revision.body}</div>
          </details>
        </section>
      </article>
    </Layouts.app>
    """
  end

  defp reading_find_target(piece, segments, query) do
    if reference_markers(segments) == [] do
      case StillWeb.PieceFind.first_match_line(piece.body, query) do
        nil -> nil
        line -> {"file-passage-#{line}", line}
      end
    else
      segments
      |> reading_segments()
      |> Enum.with_index()
      |> Enum.find_value(fn {segment, index} ->
        case segment do
          %{kind: :text, raw: raw, start_line: start_line} ->
            if line = StillWeb.PieceFind.first_match_line(raw, query) do
              line = line + start_line - 1
              {"linked-passage-#{index}-#{line}", line}
            end

          %{status: :available, source: source} ->
            if StillWeb.PieceFind.first_match_line(source.body, query),
              do: {"linked-poem-#{index}", nil}

          _ ->
            nil
        end
      end)
    end
  end

  defp reading_find_text(piece, segments) do
    if reference_markers(segments) == [] do
      piece.body
    else
      segments
      |> reading_segments()
      |> Enum.map_join("\n", fn segment ->
        case segment do
          %{kind: :text, raw: raw} -> raw
          %{status: :available, source: source} -> source.body
          _ -> ""
        end
      end)
    end
  end

  defp historical_source_label(source) do
    [
      "From the historical List “#{source["title"] || "Untitled"}”",
      if(source["notebook"],
        do:
          Writing.Geography.reference_label(
            Writing.geography(%{origin: "before", notebook: source["notebook"]}),
            source["source_number"]
          )
      )
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp menu_filename(%{relative_path: relative}, _, _)
       when is_binary(relative) and relative != "", do: Path.basename(relative)

  defp menu_filename(_, destination, body),
    do: destination |> Still.Writing.Files.proposed_path(body) |> Path.basename()
end
