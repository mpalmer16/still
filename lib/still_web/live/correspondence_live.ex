defmodule StillWeb.CorrespondenceLive do
  use StillWeb, :live_view

  on_mount {StillWeb.CorrespondenceWorkspace, :appearance}

  alias Still.{Correspondence, Next, Poems, Storage}

  alias Still.Correspondence.{
    Appearance,
    Calendar,
    CalendarImport,
    Funding,
    FundingImport,
    Planning,
    FundingApplications,
    SubmissionWindows,
    Recurrence,
    Icons,
    PacketExports,
    PacketNotes,
    PlaceDirectory,
    WorkDirectory,
    PacketDirectory,
    PlaceImport,
    Proofs
  }

  alias StillWeb.{
    CorrespondenceHome,
    CorrespondenceCalendar,
    CorrespondenceDirectories,
    CorrespondenceFunding,
    CorrespondenceImport,
    CorrespondencePlaces,
    CorrespondenceWork,
    CorrespondenceWorkspace
  }

  @funding_actions [
    :funding,
    :funding_applications,
    :new_funding,
    :funding_opportunity,
    :import_funding
  ]

  @impl true
  def mount(params, _session, socket) do
    appearance = Appearance.current()

    {:ok,
     socket
     |> allow_upload(:places, accept: ~w(.json), max_entries: 1, max_file_size: 1_048_576)
     |> allow_upload(:events, accept: ~w(.json), max_entries: 1, max_file_size: 1_048_576)
     |> allow_upload(:funding, accept: ~w(.json), max_entries: 1, max_file_size: 1_048_576)
     |> assign(
       still_path: still_path(params),
       notice: nil,
       problem: nil,
       search: "",
       works_limit: 40,
       submission_focus: false,
       place_icons: %{},
       places_filters: PlaceDirectory.browse([], [], %{}).filters,
       places_directory: nil,
       places_page_active?: false,
       directory_action: nil,
       works_directory: WorkDirectory.browse([], [], %{}),
       packets_directory: PacketDirectory.browse([], [], [], %{}),
       cover_letter_choices: [],
       cover_letter_preview: nil,
       cover_letter_problem: nil,
       form: %{},
       revisions: [],
       journal_packets: [],
       packet_search: "",
       packet_tags: %{},
       packet_tag: "",
       import_plan: nil,
       import_result: nil,
       funding_opportunities: [],
       funding_filters: %{},
       funding_today: nil,
       funding_opportunity: nil,
       funding_form: nil,
       funding_import_plan: nil,
       funding_import_result: nil,
       json_export: nil,
       json_export_label: nil,
       planning: nil,
       upcoming_events: [],
       dashboard_tasks: [],
       funding_choices: [],
       events_problem: nil,
       calendar_events: [],
       calendar_tasks: [],
       calendar_today: NaiveDateTime.local_now() |> NaiveDateTime.to_date(),
       calendar_month:
         NaiveDateTime.local_now() |> NaiveDateTime.to_date() |> Date.beginning_of_month(),
       calendar_selected: nil,
       calendar_query: "",
       calendar_cancelled: false,
       calendar_hidden: false,
       calendar_view: "calendar",
       calendar_page: 1,
       calendar_range: "upcoming",
       calendar_source: "events",
       calendar_nearby_windows: false,
       reading_periods: nil,
       reading_periods_problem: nil,
       calendar_event: nil,
       calendar_event_form: %{},
       calendar_import_plan: nil,
       calendar_import_result: nil,
       correspondence_light?: appearance.light?,
       correspondence_color: appearance.color,
       proof_sources: [],
       comparison: nil,
       proof_problem: nil,
       proof_plain: false,
       packet_preview: [],
       packet_preview_problem: nil,
       packet_notes: nil,
       pdf_request: nil,
       pdf_exporting?: false,
       packet_export_notice: nil,
       last_packet_export: nil
     )}
  end

  # Rebuild only known local reader routes. Never accept a redirect URL.
  defp still_path(%{"reading" => id}) do
    case Still.Writing.ReadingPlace.last() do
      %{entry: entry} = place ->
        if to_string(entry.id) == id, do: StillWeb.ReadingLinks.resume(place), else: ~p"/"

      _ ->
        ~p"/"
    end
  end

  defp still_path(%{"wander" => id}) when is_binary(id) do
    if Regex.match?(~r/\A[1-9][0-9]{0,17}\z/, id), do: ~p"/w/#{id}?read=1", else: ~p"/"
  end

  defp still_path(%{"saved" => id}) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> ~p"/writing/#{uuid}"
      _ -> ~p"/"
    end
  end

  defp still_path(_), do: ~p"/"

  @impl true
  def handle_params(params, _uri, socket) do
    socket = assign(socket, json_export: nil, json_export_label: nil)
    location = Storage.collection_location()
    action = socket.assigns.live_action

    previous_location = socket.assigns[:location]

    same_directory? =
      action in [:journals, :collection, :packets] && socket.assigns.directory_action == action &&
        location.available && location.configured && previous_location &&
        previous_location.available &&
        is_nil(socket.assigns.problem) && previous_location.scope == location.scope &&
        previous_location.folder == location.folder

    if same_directory? do
      {:noreply, put_directory(socket, action, params)}
    else
      {:noreply, socket} =
        cond do
          !location.configured || !location.available ->
            {:noreply,
             assign(socket,
               location: location,
               page_title: "Correspondence",
               problem: collection_problem(location),
               overview: %{journals: [], packets: [], pieces: []},
               piece: nil,
               journal: nil,
               packet: nil,
               history: [],
               overlap: [],
               form: %{}
             )}

          action in [:home, :collection, :journals, :import_journals, :packets] ->
            load_overview(socket, location, action, params)

          action in @funding_actions ->
            load_funding(socket, location, action, params)

          action in [:new_calendar_event, :edit_calendar_event] ->
            load_calendar_event(socket, location, params["id"])

          action in [:calendar, :import_calendar] ->
            load_calendar(socket, location, params)

          action == :piece ->
            load_piece(socket, location, params["id"], params)

          action in [:new_journal, :journal] ->
            load_journal(socket, location, params["id"])

          action in [:new_packet, :packet] ->
            load_packet(socket, location, params["id"], params)

          true ->
            {:noreply, socket}
        end

      socket = assign(socket, places_page_active?: action == :journals, directory_action: action)

      socket =
        if action in [:journals, :collection, :packets],
          do: put_directory(socket, action, params),
          else: socket

      {:noreply, socket |> load_place_icons() |> load_next_links(action)}
    end
  end

  defp load_next_links(socket, action) do
    source =
      case action do
        :piece -> {"piece", socket.assigns.piece}
        :journal -> {"journal", socket.assigns.journal}
        :packet -> {"packet", socket.assigns.packet}
        :edit_calendar_event -> {"event", socket.assigns.calendar_event}
        :funding_opportunity -> {"funding", socket.assigns.funding_opportunity}
        _ -> nil
      end

    with nil <- socket.assigns.problem,
         {type, %{id: id}} <- source,
         target = %{type: type, id: id} do
      location = socket.assigns.location

      case Next.for_target(location, target) do
        {:ok, tasks} ->
          assign(socket,
            next_target: target,
            related_tasks: Next.view(tasks, "open", Next.today())
          )

        {:error, _} ->
          assign(socket, next_target: target, related_tasks: [])
      end
    else
      _ -> assign(socket, next_target: nil, related_tasks: [])
    end
  end

  defp load_funding(socket, location, action, params) do
    socket =
      assign(socket,
        location: location,
        overview: empty_overview(),
        piece: nil,
        journal: nil,
        packet: nil,
        problem: nil,
        funding_today: NaiveDateTime.local_now() |> NaiveDateTime.to_date(),
        funding_opportunity: nil,
        funding_applications: [],
        funding_form: nil,
        funding_import_plan: nil,
        funding_import_result: nil
      )

    case action do
      :funding ->
        {:noreply,
         socket
         |> assign(page_title: "Funding", funding_filters: params)
         |> refresh_funding_directory()}

      :funding_applications ->
        filter = if params["status"] in ["sent", "drafts"], do: params["status"], else: "all"

        socket =
          assign(socket, page_title: "Funding applications", funding_application_filter: filter)

        case FundingApplications.directory(location, filter) do
          {:ok, applications} -> {:noreply, assign(socket, funding_applications: applications)}
          {:error, message} -> {:noreply, assign(socket, problem: message)}
        end

      :new_funding ->
        {:noreply,
         assign(socket, page_title: "Add funding opportunity", funding_form: funding_form(%{}))}

      :funding_opportunity ->
        with {:ok, opportunity} <- Funding.get(location, params["id"]),
             {:ok, applications} <- FundingApplications.list(location),
             {:ok, overview} <- Correspondence.packet_directory_overview(location) do
          {:noreply,
           assign(socket,
             page_title: opportunity.name,
             funding_opportunity: opportunity,
             overview: overview,
             funding_applications:
               Enum.filter(applications, &(&1["opportunity_id"] == opportunity.id)),
             funding_form: funding_form(opportunity)
           )}
        else
          {:error, message} ->
            {:noreply, assign(socket, page_title: "Funding opportunity", problem: message)}
        end

      :import_funding ->
        {:noreply, assign(socket, page_title: "Import Funding")}
    end
  end

  defp refresh_funding_directory(socket) do
    case Funding.list(socket.assigns.location) do
      {:ok, opportunities} -> assign(socket, funding_opportunities: opportunities)
      {:error, message} -> assign(socket, funding_opportunities: [], problem: message)
    end
  end

  defp funding_form(opportunity) do
    attrs = Map.new(Funding.atom_fields(), &{Atom.to_string(&1), Map.get(opportunity, &1)})
    to_form(attrs, as: :funding)
  end

  defp load_calendar(socket, location, params) do
    today = NaiveDateTime.local_now() |> NaiveDateTime.to_date()

    source =
      case params do
        %{"show" => source} when source in ["events", "funding", "reading"] -> source
        %{"windows" => "true"} -> "reading"
        _ -> "events"
      end

    selected =
      case Date.from_iso8601(to_string(params["date"] || "")) do
        {:ok, date} -> date
        _ -> nil
      end

    month =
      case Date.from_iso8601(to_string(params["month"] || "") <> "-01") do
        {:ok, date} -> date
        _ -> Date.beginning_of_month(selected || today)
      end

    nearby_only? = source == "reading" && params["nearby_windows"] == "true"

    query =
      if is_binary(params["q"]),
        do: params["q"] |> String.trim() |> String.slice(0, 300),
        else: ""

    {reading_periods, reading_periods_problem} =
      if source == "reading" && socket.assigns.live_action == :calendar do
        case Correspondence.journals(location) do
          {:ok, places} ->
            {SubmissionWindows.monthly_timeline(places, month, today, nearby_only?, query), nil}

          {:error, message} ->
            {nil, message}
        end
      else
        {nil, nil}
      end

    socket =
      assign(socket,
        location: location,
        overview: empty_overview(),
        piece: nil,
        journal: nil,
        packet: nil,
        calendar_today: today,
        calendar_month: month,
        calendar_selected: selected,
        calendar_query: query,
        calendar_cancelled: source == "events" && params["cancelled"] == "true",
        calendar_hidden: source == "events" && params["hidden"] == "true",
        calendar_view:
          if(source != "reading" && params["view"] == "list", do: "list", else: "calendar"),
        calendar_range: if(params["range"] == "all", do: "all", else: "upcoming"),
        calendar_source: source,
        calendar_nearby_windows: nearby_only?,
        reading_periods: reading_periods,
        reading_periods_problem: reading_periods_problem,
        calendar_page:
          case Integer.parse(to_string(params["page"] || "1")) do
            {page, ""} when page > 0 -> min(page, 100_000)
            _ -> 1
          end,
        page_title:
          if(socket.assigns.live_action == :import_calendar,
            do: "Import events",
            else: "Calendar"
          )
      )

    result =
      case {socket.assigns.live_action, source} do
        {:import_calendar, _} -> {:ok, []}
        {:calendar, "reading"} -> {:ok, []}
        {:calendar, "funding"} -> Calendar.funding_entries(location)
        {:calendar, "events"} -> Calendar.list(location)
      end

    tasks =
      if socket.assigns.live_action == :calendar && source == "events",
        do: Next.list(location),
        else: {:ok, []}

    with {:ok, events} <- result, {:ok, tasks} <- tasks do
      {:noreply,
       assign(socket,
         calendar_events: events,
         calendar_tasks: Next.calendar_entries(tasks),
         problem: nil
       )}
    else
      {:error, message} ->
        {:noreply, assign(socket, calendar_events: [], calendar_tasks: [], problem: message)}
    end
  end

  defp load_calendar_event(socket, location, id) do
    today = NaiveDateTime.local_now() |> NaiveDateTime.to_date()
    result = if id, do: Calendar.get(location, id), else: {:ok, nil}

    case result do
      {:ok, event} ->
        {:noreply,
         assign(socket,
           location: location,
           overview: empty_overview(),
           piece: nil,
           journal: nil,
           packet: nil,
           calendar_event: event,
           calendar_event_form: calendar_event_form(event, today),
           page_title: if(event, do: "Edit event", else: "New event"),
           problem: nil
         )}

      {:error, message} ->
        {:noreply,
         assign(socket,
           location: location,
           overview: empty_overview(),
           calendar_event: nil,
           calendar_event_form: %{},
           page_title: "Calendar",
           problem: message
         )}
    end
  end

  defp calendar_event_form(event, today) do
    fields =
      ~w(external_id title date start_time end_time end_date timezone venue address url notes category status)

    form =
      Map.new(fields, fn key ->
        {key,
         if(event,
           do: Map.get(event, key, Map.get(event, String.to_existing_atom(key))) || "",
           else: ""
         )}
      end)

    recurrence = if event, do: Map.get(event, :recurrence, Map.get(event, "recurrence"))

    form
    |> Map.put(
      "external_id",
      if(event, do: form["external_id"], else: "still-" <> Ecto.UUID.generate())
    )
    |> Map.put("date", if(event, do: form["date"], else: Date.to_iso8601(today)))
    |> Map.put("category", if(form["category"] == "", do: "other", else: form["category"]))
    |> Map.put("status", if(form["status"] == "", do: "scheduled", else: form["status"]))
    |> Map.put("repeat_frequency", if(recurrence, do: recurrence["frequency"], else: "none"))
    |> Map.put(
      "repeat_interval",
      if(recurrence, do: to_string(recurrence["interval"] || 1), else: "1")
    )
    |> Map.put("repeat_until", (recurrence && recurrence["until"]) || "")
    |> Map.put("repeat_weekday", (recurrence && recurrence["weekday"]) || "")
    |> Map.put(
      "repeat_week_of_month",
      if(recurrence && recurrence["week_of_month"],
        do: to_string(recurrence["week_of_month"]),
        else: ""
      )
    )
    |> Map.put(
      "repeat_excluded_dates",
      if(recurrence, do: Enum.join(recurrence["excluded_dates"] || [], ", "), else: "")
    )
  end

  defp calendar_occurrences(%{calendar_source: "reading"}), do: []

  defp calendar_occurrences(assigns) do
    grid_start =
      assigns.calendar_month
      |> Date.beginning_of_month()
      |> then(&Date.add(&1, 1 - Date.day_of_week(&1, :sunday)))

    agenda_start = assigns.calendar_selected || assigns.calendar_today
    agenda_end = if assigns.calendar_selected, do: agenda_start, else: Date.add(agenda_start, 366)

    windows =
      Recurrence.occurrences(assigns.calendar_events, grid_start, Date.add(grid_start, 41)) ++
        Recurrence.occurrences(assigns.calendar_events, agenda_start, agenda_end)

    # The list's All dates view also keeps old one-off events available without expanding unbounded repeat series.
    one_off =
      if assigns.calendar_view == "list",
        do:
          Enum.flat_map(assigns.calendar_events, fn event ->
            if assigns.calendar_range == "all" or
                 is_nil(Map.get(event, :recurrence, Map.get(event, "recurrence"))) do
              {:ok, date} = Date.from_iso8601(value(event, :date))
              Recurrence.occurrences([event], date, date)
            else
              []
            end
          end),
        else: []

    (windows ++ one_off) |> Enum.uniq_by(& &1.occurrence_key)
  end

  defp put_directory(socket, :journals, params), do: put_places_directory(socket, params)

  defp put_directory(socket, :collection, params),
    do:
      assign(socket,
        works_directory:
          WorkDirectory.browse(
            socket.assigns.overview.pieces,
            socket.assigns.overview.packets,
            params,
            Still.Writing.Tags.packet_choices(
              socket.assigns.location.scope,
              socket.assigns.overview.pieces
            )
          )
      )

  defp put_directory(socket, :packets, params),
    do:
      assign(socket,
        packets_directory:
          PacketDirectory.browse(
            socket.assigns.overview.packets,
            socket.assigns.overview.journals,
            Map.get(socket.assigns.overview, :packet_pieces, socket.assigns.overview.pieces),
            params,
            Map.get(socket.assigns.overview, :packet_search_texts, %{})
          )
      )

  defp directory_path(:collection, filters), do: ~p"/correspondence/writing?#{filters}"
  defp directory_path(:packets, filters), do: ~p"/correspondence/packets?#{filters}"

  defp put_places_directory(socket, params) do
    directory =
      PlaceDirectory.browse(
        socket.assigns.overview.journals,
        socket.assigns.overview.packets,
        params
      )

    assign(socket, places_directory: directory, places_filters: directory.filters)
  end

  defp places_path(filters) do
    defaults = PlaceDirectory.browse([], [], %{}).filters

    params =
      Map.reject(filters, fn {key, value} -> to_string(value) == to_string(defaults[key]) end)

    if map_size(params) == 0,
      do: ~p"/correspondence/journals",
      else: ~p"/correspondence/journals?#{params}"
  end

  defp load_place_icons(socket) do
    journals =
      cond do
        not is_nil(socket.assigns.problem) ->
          []

        socket.assigns.live_action == :journal && socket.assigns.journal ->
          [socket.assigns.journal]

        socket.assigns.live_action == :journals ->
          socket.assigns.overview.journals

        socket.assigns.live_action == :home ->
          Enum.filter(
            socket.assigns.overview.journals,
            &(&1.shortlisted && Correspondence.active_journal?(&1))
          )

        true ->
          []
      end

    location = socket.assigns.location

    cached = Icons.cached_many(location, journals)

    icons =
      Map.new(journals, fn journal ->
        {journal.id,
         case cached[journal.id] do
           {:ok, uri} -> uri
           _ -> nil
         end}
      end)

    missing_icons =
      Enum.filter(journals, fn journal ->
        cached[journal.id] == :missing and Icons.candidates(journal) != []
      end)

    socket = assign(socket, place_icons: icons)

    if connected?(socket) do
      socket = cancel_async(socket, :place_icons)

      if Application.get_env(:still, :fetch_place_icons, true) && missing_icons != [] do
        parent = self()

        fetcher =
          Application.get_env(
            :still,
            :place_icon_fetcher,
            &Still.Correspondence.IconFetcher.fetch/1
          )

        start_async(socket, :place_icons, fn ->
          missing_icons
          |> Task.async_stream(
            fn journal ->
              uri = Icons.ensure_missing(location, journal, fetcher)

              send(
                parent,
                {:place_icon, location.scope, journal.id, Icons.source_key(journal), uri}
              )
            end,
            max_concurrency: 4,
            timeout: 30_000,
            on_timeout: :kill_task
          )
          |> Stream.run()
        end)
      else
        socket
      end
    else
      socket
    end
  end

  @impl true
  def handle_async(:place_icons, _result, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:place_icon, scope, id, source_key, uri}, socket) do
    journal = Enum.find(socket.assigns.overview.journals, &(&1.id == id))

    if socket.assigns.location.scope == scope && Storage.collection_location().scope == scope &&
         journal && Icons.source_key(journal) == source_key do
      {:noreply, assign(socket, place_icons: Map.put(socket.assigns.place_icons, id, uri))}
    else
      {:noreply, socket}
    end
  end

  defp funding_packets(overview, opportunity) when is_map(opportunity) do
    Enum.filter(overview.packets, &(&1.funding_id == opportunity.id))
  end

  defp funding_packets(_overview, _opportunity), do: []

  defp dashboard_tasks(location) do
    case Next.list(location) do
      {:ok, tasks} -> Next.view(tasks, "open", Next.today()) |> Enum.take(5)
      _ -> []
    end
  end

  defp load_overview(socket, location, action, params) do
    result =
      if action == :packets,
        do: Correspondence.packet_directory_overview(location),
        else: Correspondence.focused_overview(location)

    case result do
      {:ok, overview} ->
        {events, events_problem} =
          if action == :home do
            case Calendar.upcoming(
                   location,
                   NaiveDateTime.local_now() |> NaiveDateTime.to_date(),
                   10
                 ) do
              {:ok, events} -> {events, nil}
              {:error, message} -> {[], message}
            end
          else
            {[], nil}
          end

        {:noreply,
         assign(socket,
           planning:
             if(action == :home,
               do: Planning.load(location, overview, params)
             ),
           upcoming_events: events,
           dashboard_tasks: if(action == :home, do: dashboard_tasks(location), else: []),
           events_problem: events_problem,
           location: location,
           overview: overview,
           page_title: title_for(action),
           problem: nil,
           piece: nil,
           journal: nil,
           packet: nil,
           history: [],
           overlap: [],
           form: %{}
         )}

      {:error, message} ->
        {:noreply,
         assign(socket,
           location: location,
           planning: nil,
           overview: empty_overview(),
           problem: message,
           page_title: title_for(action)
         )}
    end
  end

  defp load_piece(socket, location, id, params) do
    with {:ok, piece} <- Poems.get(location, id),
         {:ok, history} <- Correspondence.history(location, id),
         {:ok, revisions} <- Poems.revisions(location, id),
         {:ok, journals} <- Correspondence.journals(location) do
      sources = Proofs.sources(piece, revisions, history)
      requested = params["compare"]

      source =
        if requested == "latest",
          do: List.first(sources),
          else: Enum.find(sources, &(&1.key == requested))

      proof_problem =
        cond do
          requested == "latest" && sources == [] ->
            "This work has no earlier saves or sent copies yet."

          requested && is_nil(source) ->
            "That version isn't available for this work. Your current words are shown."

          true ->
            nil
        end

      {:noreply,
       assign(socket,
         location: location,
         overview: %{journals: journals, pieces: [], packets: []},
         piece: piece,
         submission_focus:
           Map.get(Correspondence.writing_status(location).focused, piece.id, false),
         history: history,
         revisions: revisions,
         proof_sources: sources,
         comparison: if(source, do: Proofs.compare(source, piece)),
         proof_problem: proof_problem,
         proof_plain: params["view"] == "plain",
         journal: nil,
         packet: nil,
         page_title: Poems.display_title(piece),
         problem: nil
       )}
    else
      {:error, message} ->
        {:noreply,
         assign(socket, location: location, problem: message, piece: nil, page_title: "Works")}
    end
  end

  defp load_journal(socket, location, nil) do
    {:noreply,
     assign(socket,
       location: location,
       overview: empty_overview(),
       journal: nil,
       journal_packets: [],
       packet: nil,
       page_title: "A new place",
       form: journal_defaults(),
       problem: nil
     )}
  end

  defp load_journal(socket, location, id) do
    with {:ok, journal} <- Correspondence.journal(location, id),
         {:ok, overview} <-
           Correspondence.focused_overview(location, journal.possible_piece_ids || []) do
      journal_packets = Enum.filter(overview.packets, &(&1.journal_id == journal.id))

      {:noreply,
       assign(socket,
         location: location,
         overview: overview,
         journal: journal,
         journal_packets: journal_packets,
         packet: nil,
         form: journal,
         page_title: journal.name,
         problem: nil
       )}
    else
      {:error, message} ->
        {:noreply,
         assign(socket,
           location: location,
           journal: nil,
           journal_packets: [],
           problem: message,
           page_title: "Place"
         )}
    end
  end

  defp refresh_packet_preview(
         %{assigns: %{packet: %{snapshot: %{pieces: pieces}} = packet}} = socket
       ),
       do:
         assign(socket,
           packet_preview: pieces,
           packet_preview_problem: nil,
           cover_letter_preview: %{body: packet.cover_letter || "", title: "Cover letter as sent"},
           cover_letter_problem: nil
         )

  defp refresh_packet_preview(socket) do
    result =
      Correspondence.manuscript_preview(
        socket.assigns.location,
        socket.assigns.form[:piece_ids] || []
      )

    socket =
      case result do
        {:ok, pieces} -> assign(socket, packet_preview: pieces, packet_preview_problem: nil)
        {:error, message} -> assign(socket, packet_preview: [], packet_preview_problem: message)
      end

    put_cover_letter_preview(socket)
  end

  defp put_cover_letter_preview(socket) do
    id = socket.assigns.form[:cover_letter_piece_id]

    if id not in [nil, ""] do
      case Correspondence.manuscript_preview(socket.assigns.location, [id]) do
        {:ok, [piece]} ->
          assign(socket, cover_letter_preview: piece, cover_letter_problem: nil)

        {:error, message} ->
          assign(socket, cover_letter_preview: nil, cover_letter_problem: message)
      end
    else
      assign(socket, cover_letter_preview: nil, cover_letter_problem: nil)
    end
  end

  defp manuscript_text(piece) do
    if Map.get(piece, :title_in_body, true),
      do: piece.body,
      else: piece.title <> "\n\n" <> piece.body
  end

  defp load_packet(socket, location, nil, params) do
    previous = previous_packet(location, params["from"])
    keep_ids = if previous, do: previous.piece_ids, else: []

    with {:ok, overview} <- Correspondence.focused_overview(location, keep_ids),
         {:ok, funding} <- Funding.list(location) do
      defaults =
        packet_defaults_from(overview, params, previous)
        |> packet_destination(overview, funding, params)

      {:noreply,
       assign(socket,
         location: location,
         overview: overview,
         packet: nil,
         funding_choices: funding,
         packet_tags: Still.Writing.Tags.packet_choices(location.scope, overview.pieces),
         packet_tag: "",
         journal: Enum.find(overview.journals, &(&1.id == defaults.journal_id)),
         page_title: "A new packet",
         form: defaults,
         overlap: overlap_rows(location, defaults.piece_ids, nil),
         problem: nil,
         packet_notes: nil,
         cover_letter_choices: [],
         packet_export_notice: nil,
         last_packet_export: nil
       )
       |> refresh_packet_preview()}
    else
      {:error, message} ->
        {:noreply,
         assign(socket,
           location: location,
           problem: message,
           overview: empty_overview(),
           page_title: "Packet"
         )}
    end
  end

  defp load_packet(socket, location, id, _params) do
    with {:ok, packet} <- Correspondence.packet(location, id),
         {:ok, overview} <- Correspondence.focused_overview(location, packet.piece_ids),
         {:ok, funding} <- Funding.list(location) do
      overlap = packet_overlaps(location, packet)

      {notes, notes_problem} =
        case PacketNotes.get(location, packet) do
          {:ok, notes} -> {notes, nil}
          {:error, message} -> {nil, message}
        end

      {:noreply,
       assign(socket,
         location: location,
         overview: overview,
         packet: packet,
         funding_choices: funding,
         packet_tags: Still.Writing.Tags.packet_choices(location.scope, overview.pieces),
         packet_tag: "",
         journal: Enum.find(overview.journals, &(&1.id == packet.journal_id)),
         form: packet,
         overlap: overlap,
         page_title: packet.title,
         packet_notes: notes,
         cover_letter_choices: [],
         packet_export_notice: nil,
         last_packet_export: nil,
         problem: notes_problem
       )
       |> refresh_packet_preview()}
    else
      {:error, message} ->
        {:noreply,
         assign(socket, location: location, problem: message, packet: nil, page_title: "Packet")}
    end
  end

  defp collection_problem(%{error: error}) when is_binary(error),
    do: String.replace(error, "backup folder", "collection folder")

  defp collection_problem(_), do: "Choose an available collection folder to use Correspondence."

  @impl true
  def handle_event("dismiss_correspondence_notice", _, socket),
    do: {:noreply, assign(socket, notice: nil)}

  @impl true
  def handle_event(
        "compare_work",
        %{"proof" => %{"source" => key}},
        %{assigns: %{live_action: :piece, piece: piece}} = socket
      )
      when not is_nil(piece) do
    if Enum.any?(socket.assigns.proof_sources, &(&1.key == key)) do
      params = [compare: key] ++ if(socket.assigns.proof_plain, do: [view: "plain"], else: [])
      {:noreply, push_patch(socket, to: ~p"/correspondence/writing/#{piece.id}?#{params}")}
    else
      {:noreply, assign(socket, :proof_problem, "That version isn't available for this work.")}
    end
  end

  def handle_event("compare_work", _, socket), do: {:noreply, socket}

  def handle_event(
        "toggle_submission_focus",
        _,
        %{assigns: %{live_action: :piece, piece: piece}} = socket
      )
      when not is_nil(piece) do
    marked? = !socket.assigns.submission_focus

    case Correspondence.set_focus(socket.assigns.location, piece.id, marked?) do
      :ok -> {:noreply, assign(socket, submission_focus: marked?)}
      {:error, message} -> {:noreply, assign(socket, problem: message)}
    end
  end

  def handle_event("validate_places_upload", _, socket),
    do: {:noreply, assign(socket, import_plan: nil, import_result: nil, problem: nil)}

  def handle_event("preview_places_import", _, socket) do
    {completed, pending} = uploaded_entries(socket, :places)

    if length(completed) == 1 && pending == [] &&
         upload_errors(socket.assigns.uploads.places) == [] do
      [result] =
        consume_uploaded_entries(socket, :places, fn %{path: path}, _entry ->
          result =
            with {:ok, bytes} <- File.read(path),
                 do: PlaceImport.preview(socket.assigns.location, bytes)

          {:ok, result}
        end)

      case result do
        {:ok, plan} ->
          {:noreply, assign(socket, import_plan: plan, import_result: nil, problem: nil)}

        {:error, reason} ->
          {:noreply,
           assign(socket, import_plan: nil, import_result: nil, problem: import_problem(reason))}
      end
    else
      {:noreply,
       assign(socket,
         import_plan: nil,
         import_result: nil,
         problem: "Choose one JSON file and wait for its upload to finish."
       )}
    end
  end

  def handle_event("import_places", _, %{assigns: %{import_plan: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("import_places", _, socket) do
    result = PlaceImport.commit(socket.assigns.import_plan)
    {:noreply, assign(socket, import_plan: nil, import_result: result, problem: nil)}
  end

  def handle_event(
        "filter_funding",
        %{"funding" => params},
        %{assigns: %{live_action: :funding}} = socket
      ) do
    filters = Map.take(params, ~w(q kind deadline starred))
    {:noreply, push_patch(socket, to: ~p"/correspondence/funding?#{filters}", replace: true)}
  end

  def handle_event(
        "set_funding_highlight",
        %{"id" => id, "highlighted" => value},
        %{assigns: %{live_action: :funding, funding_opportunities: opportunities}} = socket
      )
      when is_binary(id) and value in ["true", "false"] do
    with %{id: ^id} = item <- Enum.find(opportunities, &(&1.id == id)),
         {:ok, saved} <- Funding.set_highlighted(socket.assigns.location, item, value == "true") do
      rows = Enum.map(opportunities, fn row -> if row.id == id, do: saved, else: row end)

      {:noreply,
       assign(socket,
         funding_opportunities: rows,
         problem: nil,
         notice: nil,
         json_export: nil,
         json_export_label: nil
       )}
    else
      nil ->
        {:noreply, socket}

      {:error, message} ->
        {:noreply,
         socket
         |> refresh_funding_directory()
         |> assign(problem: message, notice: nil, json_export: nil, json_export_label: nil)}
    end
  end

  def handle_event("set_funding_highlight", _, socket), do: {:noreply, socket}

  def handle_event(
        "validate_funding",
        %{"funding" => attrs},
        %{assigns: %{funding_form: %Phoenix.HTML.Form{} = form}} = socket
      ) do
    attrs = Map.merge(form.params, Map.take(attrs, Funding.fields()))
    {:noreply, assign(socket, funding_form: to_form(attrs, as: :funding))}
  end

  def handle_event(
        "save_funding",
        %{"funding" => attrs},
        %{assigns: %{live_action: action, funding_form: %Phoenix.HTML.Form{} = form}} = socket
      )
      when action in [:new_funding, :funding_opportunity] do
    opportunity = socket.assigns.funding_opportunity
    attrs = Map.merge(form.params, Map.take(attrs, Funding.fields()))

    case Funding.save(
           socket.assigns.location,
           attrs,
           opportunity && opportunity.id,
           opportunity && opportunity.token
         ) do
      {:ok, saved} ->
        socket = assign(socket, notice: "Funding opportunity saved.", problem: nil)

        if action == :new_funding do
          {:noreply, push_patch(socket, to: ~p"/correspondence/funding/#{saved.id}")}
        else
          {:noreply,
           assign(socket,
             funding_opportunity: saved,
             funding_form: funding_form(saved),
             page_title: saved.name
           )}
        end

      {:error, message} ->
        {:noreply,
         assign(socket, funding_form: to_form(attrs, as: :funding), problem: message, notice: nil)}
    end
  end

  def handle_event(
        "validate_funding_upload",
        _,
        %{assigns: %{live_action: :import_funding}} = socket
      ),
      do:
        {:noreply,
         assign(socket, funding_import_plan: nil, funding_import_result: nil, problem: nil)}

  def handle_event(
        "preview_funding_import",
        _,
        %{assigns: %{live_action: :import_funding}} = socket
      ) do
    {completed, pending} = uploaded_entries(socket, :funding)

    result =
      if length(completed) == 1 && pending == [] &&
           upload_errors(socket.assigns.uploads.funding) == [] do
        [result] =
          consume_uploaded_entries(socket, :funding, fn %{path: path}, _entry ->
            result =
              with {:ok, bytes} <- File.read(path),
                   do: FundingImport.preview(socket.assigns.location, bytes)

            {:ok, result}
          end)

        result
      else
        {:error, "Choose one JSON file and wait for its upload to finish."}
      end

    case result do
      {:ok, plan} ->
        {:noreply,
         assign(socket, funding_import_plan: plan, funding_import_result: nil, problem: nil)}

      {:error, reason} ->
        {:noreply,
         assign(socket,
           funding_import_plan: nil,
           funding_import_result: nil,
           problem: import_problem(reason)
         )}
    end
  end

  def handle_event(
        "import_funding",
        _,
        %{
          assigns: %{
            live_action: :import_funding,
            funding_import_plan: %{opportunities: [_ | _]} = plan
          }
        } = socket
      ) do
    socket = assign(socket, funding_import_plan: nil)

    case FundingImport.commit(plan) do
      {:ok, result} ->
        {:noreply, assign(socket, funding_import_result: result, problem: nil)}

      {:error, message} ->
        {:noreply, assign(socket, funding_import_result: nil, problem: message)}
    end
  end

  def handle_event("import_funding", _, socket), do: {:noreply, socket}

  def handle_event(
        "export_json",
        _,
        %{assigns: %{live_action: action, location: location}} = socket
      )
      when action in [:journals, :calendar, :funding] do
    result =
      case action do
        :journals -> Correspondence.export_places_json(location)
        :calendar -> Calendar.export_events_json(location)
        :funding -> Funding.export_json(location)
      end

    {:noreply, assign_json_export(socket, result, nil)}
  end

  def handle_event(
        "export_reading_periods",
        %{"scope" => scope},
        %{assigns: %{live_action: :calendar, calendar_source: "reading", location: location}} =
          socket
      )
      when scope in ["unconfirmed", "all"] do
    {scope, label} =
      if scope == "unconfirmed",
        do: {:unconfirmed, "Dates to confirm"},
        else: {:all, "All reading periods"}

    {:noreply,
     assign_json_export(
       socket,
       Correspondence.export_reading_periods_json(location, scope),
       label
     )}
  end

  def handle_event("export_reading_periods", _, socket), do: {:noreply, socket}

  def handle_event("close_json_export", _, socket),
    do: {:noreply, assign(socket, json_export: nil, json_export_label: nil)}

  def handle_event(
        "filter_calendar",
        %{"calendar" => params},
        %{assigns: %{calendar_source: "reading", calendar_month: month}} = socket
      ) do
    filters = %{
      "month" => Elixir.Calendar.strftime(month, "%Y-%m"),
      "show" => "reading",
      "q" => params["q"] || ""
    }

    filters =
      if checked?(params["nearby_windows"]),
        do: Map.put(filters, "nearby_windows", "true"),
        else: filters

    {:noreply, push_patch(socket, to: ~p"/correspondence/calendar?#{filters}", replace: true)}
  end

  def handle_event("filter_calendar", %{"calendar" => params}, socket) do
    filters = %{
      "month" => Elixir.Calendar.strftime(socket.assigns.calendar_month, "%Y-%m"),
      "q" => params["q"] || "",
      "cancelled" => to_string(params["cancelled"] in [true, "true"]),
      "hidden" => to_string(params["hidden"] in [true, "true"]),
      "view" => socket.assigns.calendar_view,
      "range" => params["range"] || socket.assigns.calendar_range
    }

    filters =
      if socket.assigns.calendar_selected,
        do: Map.put(filters, "date", Date.to_iso8601(socket.assigns.calendar_selected)),
        else: filters

    filters =
      if socket.assigns.calendar_source == "funding",
        do: Map.put(filters, "show", "funding"),
        else: filters

    {:noreply, push_patch(socket, to: ~p"/correspondence/calendar?#{filters}", replace: true)}
  end

  def handle_event("calendar_event_changed", %{"event" => attrs}, socket),
    do:
      {:noreply,
       assign(socket, calendar_event_form: Map.merge(socket.assigns.calendar_event_form, attrs))}

  def handle_event("save_calendar_event", %{"event" => attrs}, socket) do
    form = Map.merge(socket.assigns.calendar_event_form, attrs)
    event = socket.assigns.calendar_event

    with {:ok, recurrence} <- calendar_rule(form),
         attrs =
           Map.take(
             form,
             ~w(title date start_time end_time end_date timezone venue address url notes category status)
           )
           |> Map.put("external_id", socket.assigns.calendar_event_form["external_id"])
           |> Map.put("recurrence", recurrence),
         {:ok, _saved} <-
           Calendar.save(socket.assigns.location, attrs, event && event.id, event && event.token) do
      {:noreply,
       socket
       |> assign(notice: "Event saved.", problem: nil)
       |> push_patch(
         to:
           ~p"/correspondence/calendar?#{%{"month" => String.slice(form["date"], 0, 7), "date" => form["date"]}}"
       )}
    else
      {:error, message} -> {:noreply, assign(socket, calendar_event_form: form, problem: message)}
    end
  end

  def handle_event(action, %{"id" => id} = params, socket)
      when action in [
             "hide_calendar_event",
             "restore_calendar_event",
             "hide_calendar_series",
             "restore_calendar_series"
           ] do
    event =
      Enum.find(socket.assigns.calendar_events, &(&1.id == id && !Map.has_key?(&1, :funding_id)))

    if event do
      date =
        if action in ["hide_calendar_event", "restore_calendar_event"] and
             Map.get(event, :recurrence, Map.get(event, "recurrence")),
           do: params["date"]

      hidden = action in ["hide_calendar_event", "hide_calendar_series"]

      case Calendar.set_hidden(socket.assigns.location, id, event.token, hidden, date) do
        {:ok, saved} ->
          {:noreply,
           assign(socket,
             calendar_events:
               Enum.map(socket.assigns.calendar_events, &if(&1.id == id, do: saved, else: &1)),
             notice:
               if(hidden,
                 do: "Event hidden. Use Include hidden to show it again.",
                 else: "Event shown again."
               ),
             problem: nil
           )}

        {:error, message} ->
          {:noreply, assign(socket, problem: message)}
      end
    else
      {:noreply, assign(socket, problem: "Reopen the calendar before changing this event.")}
    end
  end

  def handle_event("validate_calendar_upload", _, socket),
    do:
      {:noreply,
       assign(socket, calendar_import_plan: nil, calendar_import_result: nil, problem: nil)}

  def handle_event("preview_calendar_import", _, socket) do
    {completed, pending} = uploaded_entries(socket, :events)

    if length(completed) == 1 && pending == [] &&
         upload_errors(socket.assigns.uploads.events) == [] do
      [result] =
        consume_uploaded_entries(socket, :events, fn %{path: path}, _entry ->
          result =
            with {:ok, bytes} <- File.read(path),
                 do: CalendarImport.preview(socket.assigns.location, bytes)

          {:ok, result}
        end)

      case result do
        {:ok, plan} ->
          {:noreply,
           assign(socket, calendar_import_plan: plan, calendar_import_result: nil, problem: nil)}

        {:error, reason} ->
          {:noreply,
           assign(socket,
             calendar_import_plan: nil,
             calendar_import_result: nil,
             problem: import_problem(reason)
           )}
      end
    else
      {:noreply,
       assign(socket,
         calendar_import_plan: nil,
         calendar_import_result: nil,
         problem: "Choose one JSON file and wait for its upload to finish."
       )}
    end
  end

  def handle_event("import_calendar", _, %{assigns: %{calendar_import_plan: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("import_calendar", _, socket) do
    case CalendarImport.commit(socket.assigns.calendar_import_plan) do
      {:ok, result} ->
        {:noreply,
         assign(socket, calendar_import_plan: nil, calendar_import_result: result, problem: nil)}

      {:error, message} ->
        {:noreply,
         assign(socket, calendar_import_plan: nil, calendar_import_result: nil, problem: message)}
    end
  end

  def handle_event("toggle_place_active", %{"id" => id}, socket) do
    journal = Enum.find(socket.assigns.overview.journals, &(&1.id == id))

    if journal do
      case Correspondence.set_journal_active(
             socket.assigns.location,
             id,
             journal.token,
             journal.inactive
           ) do
        {:ok, saved} ->
          journals =
            Enum.map(socket.assigns.overview.journals, fn j ->
              if j.id == id, do: saved, else: j
            end)

          {:noreply,
           assign(socket,
             overview: %{socket.assigns.overview | journals: journals},
             journal: saved,
             form: Map.put(socket.assigns.form, :inactive, saved.inactive),
             problem: nil,
             notice:
               if(saved.inactive,
                 do: "Place deactivated. Past submissions and notes are preserved.",
                 else: "Place reactivated."
               )
           )}

        {:error, reason} ->
          {:noreply, assign(socket, problem: reason, notice: nil)}
      end
    else
      {:noreply, assign(socket, problem: "Reopen the place before changing its status.")}
    end
  end

  def handle_event("mark_place", %{"place_id" => id, "impression" => impression}, socket) do
    case Enum.find(socket.assigns.overview.journals, &(&1.id == id)) do
      nil ->
        {:noreply,
         assign(socket,
           problem: "Reopen Places before changing this mark.",
           notice: nil
         )}

      journal ->
        case Correspondence.set_place_impression(
               socket.assigns.location,
               journal.id,
               journal.token,
               impression
             ) do
          {:ok, saved} ->
            journals =
              Enum.map(socket.assigns.overview.journals, fn j ->
                if j.id == id, do: saved, else: j
              end)

            socket =
              assign(socket,
                overview: %{socket.assigns.overview | journals: journals},
                problem: nil,
                notice: "Place mark saved."
              )

            socket =
              if socket.assigns.journal && socket.assigns.journal.id == id,
                do: assign(socket, journal: saved),
                else: socket

            socket =
              if socket.assigns.live_action == :journals,
                do: put_places_directory(socket, socket.assigns.places_filters),
                else: socket

            {:noreply, socket}

          {:error, message} ->
            {:noreply, assign(socket, problem: message, notice: nil)}
        end
    end
  end

  def handle_event("view_places", %{"impression" => impression}, socket),
    do: handle_event("filter_places", %{"places" => %{"nearby" => impression}}, socket)

  def handle_event("view_place_windows", %{"window" => window}, socket),
    do: handle_event("filter_places", %{"places" => %{"window" => window}}, socket)

  def handle_event("filter_places", %{"places" => params}, socket) do
    filters = socket.assigns.places_filters |> Map.merge(params) |> Map.put("page", "1")

    directory =
      PlaceDirectory.browse(
        socket.assigns.overview.journals,
        socket.assigns.overview.packets,
        filters
      )

    {:noreply, push_patch(socket, to: places_path(directory.filters), replace: true)}
  end

  def handle_event("sort_places", %{"column" => column}, socket) do
    filters = socket.assigns.places_filters

    direction =
      cond do
        filters["sort"] == column && filters["direction"] == "asc" -> "desc"
        filters["sort"] == column -> "asc"
        column == "last_sent" -> "desc"
        true -> "asc"
      end

    filters = Map.merge(filters, %{"sort" => column, "direction" => direction, "page" => "1"})

    directory =
      PlaceDirectory.browse(
        socket.assigns.overview.journals,
        socket.assigns.overview.packets,
        filters
      )

    {:noreply, push_patch(socket, to: places_path(directory.filters), replace: true)}
  end

  def handle_event("places_page", %{"page" => page}, socket) do
    directory =
      PlaceDirectory.browse(
        socket.assigns.overview.journals,
        socket.assigns.overview.packets,
        Map.put(socket.assigns.places_filters, "page", page)
      )

    {:noreply, push_patch(socket, to: places_path(directory.filters))}
  end

  def handle_event("filter_works", %{"works" => params}, socket) do
    filters = Map.merge(socket.assigns.works_directory.filters, params) |> Map.put("page", "1")

    directory =
      WorkDirectory.browse(
        socket.assigns.overview.pieces,
        socket.assigns.overview.packets,
        filters,
        socket.assigns.works_directory.tags
      )

    {:noreply,
     push_patch(socket, to: directory_path(:collection, directory.filters), replace: true)}
  end

  def handle_event("filter_packets", %{"packets" => params}, socket) do
    filters = Map.merge(socket.assigns.packets_directory.filters, params) |> Map.put("page", "1")

    directory =
      PacketDirectory.browse(
        socket.assigns.overview.packets,
        socket.assigns.overview.journals,
        Map.get(socket.assigns.overview, :packet_pieces, socket.assigns.overview.pieces),
        filters,
        Map.get(socket.assigns.overview, :packet_search_texts, %{})
      )

    {:noreply, push_patch(socket, to: directory_path(:packets, directory.filters), replace: true)}
  end

  def handle_event("works_page", %{"page" => page}, socket),
    do:
      {:noreply,
       push_patch(socket,
         to:
           directory_path(
             :collection,
             Map.put(socket.assigns.works_directory.filters, "page", page)
           )
       )}

  def handle_event("packets_page", %{"page" => page}, socket),
    do:
      {:noreply,
       push_patch(socket,
         to:
           directory_path(
             :packets,
             Map.put(socket.assigns.packets_directory.filters, "page", page)
           )
       )}

  def handle_event("search", %{"search" => value}, socket),
    do: {:noreply, assign(socket, search: value, works_limit: 40)}

  def handle_event("packet_search", %{"search" => value} = params, socket),
    do: {:noreply, assign(socket, packet_search: value, packet_tag: params["tag"] || "")}

  def handle_event("more_works", _, socket) do
    {:noreply,
     assign(
       socket,
       :works_limit,
       min(socket.assigns.works_limit + 40, length(socket.assigns.overview.pieces))
     )}
  end

  def handle_event("keep_possible_piece", %{"possibility" => %{"piece_id" => id}}, socket) do
    save_possibility(socket, id, true)
  end

  def handle_event("remove_possible_piece", %{"id" => id}, socket) do
    save_possibility(socket, id, false)
  end

  def handle_event("save_journal", %{"journal" => attrs}, socket) do
    journal = socket.assigns.journal
    id = journal && journal.id
    token = journal && journal.token

    attrs = Map.put(attrs, "inactive", (journal && journal.inactive) || false)
    attrs = Map.put(attrs, "verified", checked?(attrs["verified"]))

    case Correspondence.save_journal(socket.assigns.location, attrs, id, token) do
      {:ok, saved} ->
        {:noreply,
         socket
         |> assign(journal: saved, form: saved, notice: "Place saved.", problem: nil)
         |> push_patch(to: ~p"/correspondence/journals/#{saved.id}")}

      {:error, message} ->
        {:noreply, assign(socket, form: attrs, problem: message, notice: nil)}
    end
  end

  def handle_event("refresh_packet_preview", _, socket),
    do: {:noreply, socket |> assign(notice: nil) |> refresh_packet_preview()}

  def handle_event("save_packet_notes", %{"id" => id, "body" => body, "token" => token}, socket) do
    if socket.assigns.packet && socket.assigns.packet.id == id do
      case PacketNotes.save(
             socket.assigns.location,
             id,
             body,
             if(token == "", do: nil, else: token)
           ) do
        {:ok, notes} ->
          {:reply, %{ok: true, body: notes.body, token: notes.token},
           assign(socket, packet_notes: notes)}

        {:error, message} ->
          {:reply, %{error: message}, socket}
      end
    else
      {:reply, %{error: "Reopen this packet before saving notes."}, socket}
    end
  end

  def handle_event("export_packet_pdf", _, socket) do
    packet = socket.assigns.packet

    cond do
      is_nil(packet) ->
        {:noreply, assign(socket, problem: "Save this packet before exporting.")}

      socket.assigns.pdf_exporting? ->
        {:noreply, socket}

      packet_unsaved?(socket.assigns.form, packet) ->
        {:noreply, assign(socket, problem: "Save your packet changes before exporting.")}

      true ->
        case PacketExports.prepare(socket.assigns.location, packet.id) do
          {:ok, prepared} ->
            request_id = Ecto.UUID.generate()

            ticket =
              Phoenix.Token.sign(StillWeb.Endpoint, "writing-pdf-export", %{
                scope: socket.assigns.location.scope,
                id: packet.id,
                kind: "packet",
                source_token: prepared.source_token,
                request_id: request_id
              })

            {:noreply,
             socket
             |> assign(
               pdf_exporting?: true,
               pdf_request: %{id: request_id, packet_id: packet.id},
               packet_export_notice: "Preparing PDF…",
               problem: nil
             )
             |> push_event("writing-pdf-request", %{ticket: ticket, request_id: request_id})}

          {:error, message} ->
            {:noreply, assign(socket, problem: message, packet_export_notice: nil)}
        end
    end
  end

  def handle_event(event, %{"request_id" => request_id} = params, socket)
      when event in ["pdf_export_finished", "pdf_export_failed"] do
    case socket.assigns.pdf_request do
      %{id: ^request_id, packet_id: id} ->
        current? = socket.assigns[:packet] && socket.assigns.packet.id == id

        message =
          if event == "pdf_export_finished",
            do: "PDF saved: #{params["path"]}",
            else: params["message"]

        socket = assign(socket, pdf_exporting?: false, pdf_request: nil)

        socket =
          if current? do
            if event == "pdf_export_finished",
              do:
                assign(socket, packet_export_notice: message, last_packet_export: params["path"]),
              else: assign(socket, problem: message, packet_export_notice: nil)
          else
            put_flash(
              socket,
              if(event == "pdf_export_finished", do: :info, else: :error),
              message
            )
          end

        {:noreply, socket}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(event, _, socket) when event in ["pdf_export_finished", "pdf_export_failed"],
    do: {:noreply, socket}

  def handle_event("reveal_packet_export", _, socket) do
    if socket.assigns.last_packet_export,
      do:
        {:noreply,
         push_event(socket, "reveal-writing-export", %{path: socket.assigns.last_packet_export})},
      else: {:noreply, socket}
  end

  def handle_event("choose_cover_letter", _, socket) do
    case Poems.list(socket.assigns.location) do
      {:ok, pieces} -> {:noreply, assign(socket, cover_letter_choices: pieces, problem: nil)}
      {:error, message} -> {:noreply, assign(socket, problem: message)}
    end
  end

  def handle_event("duplicate_packet", _, socket) do
    packet = socket.assigns.packet

    cond do
      is_nil(packet) ->
        {:noreply, assign(socket, problem: "Save this packet before duplicating it.")}

      packet_unsaved?(socket.assigns.form, packet) ->
        {:noreply, assign(socket, problem: "Save your packet changes before duplicating it.")}

      true ->
        case Correspondence.duplicate_packet(socket.assigns.location, packet.id, packet.token) do
          {:ok, copy} ->
            {:noreply,
             socket
             |> assign(
               notice: "Duplicated as a new draft. Choose its next destination when you're ready."
             )
             |> push_patch(to: ~p"/correspondence/packets/#{copy.id}")}

          {:error, message} ->
            {:noreply, assign(socket, problem: message)}
        end
    end
  end

  def handle_event("edit_packet_piece", %{"id" => id}, socket) do
    form = socket.assigns.form
    packet = socket.assigns.packet
    allowed = id in (form[:piece_ids] || []) or id == form[:cover_letter_piece_id]

    if allowed and (is_nil(packet) or packet.status == "preparing") do
      case Correspondence.save_reviewed_packet(
             socket.assigns.location,
             packet_attrs(form),
             packet && packet.id,
             packet && packet.token,
             reviewed_packet_sources(socket.assigns)
           ) do
        {:ok, saved} ->
          {:noreply, push_navigate(socket, to: ~p"/writing/#{id}/edit?packet=#{saved.id}")}

        {:error, message} ->
          {:noreply, socket |> assign(problem: message) |> refresh_packet_preview()}
      end
    else
      {:noreply,
       assign(socket, problem: "Open a draft packet containing this writing before editing it.")}
    end
  end

  def handle_event("save_packet", %{"packet" => attrs}, socket) do
    packet = socket.assigns.packet
    id = packet && packet.id
    token = packet && packet.token

    attrs =
      attrs
      |> decode_packet_destination()
      |> Map.put("piece_ids", socket.assigns.form[:piece_ids] || [])
      |> Map.put_new("preparation_notes", if(packet, do: packet.preparation_notes, else: ""))
      |> Map.put_new("cover_letter_piece_id", socket.assigns.form[:cover_letter_piece_id])
      |> then(fn attrs ->
        if attrs["cover_letter_piece_id"] not in [nil, ""],
          do: Map.put(attrs, "cover_letter", nil),
          else: attrs
      end)

    case Correspondence.save_reviewed_packet(
           socket.assigns.location,
           attrs,
           id,
           token,
           reviewed_packet_sources(socket.assigns)
         ) do
      {:ok, saved} ->
        {:noreply,
         socket
         |> assign(packet: saved, form: saved, notice: "Packet saved.", problem: nil)
         |> push_patch(to: ~p"/correspondence/packets/#{saved.id}")}

      {:error, message} ->
        {:noreply,
         socket
         |> assign(
           form: Map.merge(socket.assigns.form, packet_form_changes(attrs)),
           problem: message,
           notice: nil
         )
         |> refresh_packet_preview()}
    end
  end

  def handle_event("toggle_piece", %{"id" => id}, socket) do
    ids = socket.assigns.form[:piece_ids] || []
    ids = if id in ids, do: Enum.reject(ids, &(&1 == id)), else: ids ++ [id]
    ids = ids

    {:noreply,
     assign(socket,
       form: Map.put(socket.assigns.form, :piece_ids, ids),
       notice: nil,
       overlap:
         overlap_rows(
           socket.assigns.location,
           ids,
           socket.assigns.packet && socket.assigns.packet.id
         )
     )
     |> refresh_packet_preview()}
  end

  def handle_event("move_piece", %{"id" => id, "direction" => direction}, socket) do
    ids = socket.assigns.form[:piece_ids] || []
    index = Enum.find_index(ids, &(&1 == id))

    next =
      if direction == "up",
        do: max((index || 0) - 1, 0),
        else: min((index || 0) + 1, length(ids) - 1)

    moved = move(ids, index, next)

    {:noreply,
     assign(socket,
       form: Map.put(socket.assigns.form, :piece_ids, moved),
       notice: nil,
       overlap:
         overlap_rows(
           socket.assigns.location,
           moved,
           socket.assigns.packet && socket.assigns.packet.id
         )
     )
     |> refresh_packet_preview()}
  end

  def handle_event("set_packet_journal", %{"packet" => attrs}, socket) do
    form = Map.merge(socket.assigns.form, packet_form_changes(attrs))
    journal_id = form[:journal_id]
    journal = Enum.find(socket.assigns.overview.journals, &(&1.id == journal_id))

    {:noreply,
     assign(socket,
       form: Map.put(form, :journal_id, journal_id),
       journal: journal,
       notice: nil,
       overlap:
         overlap_rows(
           socket.assigns.location,
           form[:piece_ids] || [],
           socket.assigns.packet && socket.assigns.packet.id
         )
     )
     |> put_cover_letter_preview()}
  end

  def handle_event("submit_packet", %{"date" => date} = attrs, socket) do
    packet = socket.assigns.packet

    cond do
      is_nil(packet) ->
        {:noreply, assign(socket, problem: "Save this packet before marking it sent.")}

      packet_unsaved?(socket.assigns.form, packet) ->
        {:noreply,
         assign(socket,
           problem: "Save your packet changes and review the manuscript before marking it sent."
         )}

      true ->
        case Correspondence.submit(
               socket.assigns.location,
               packet.id,
               packet.token,
               date,
               attrs["confirmation"]
             ) do
          {:ok, sent} ->
            {:noreply,
             socket
             |> assign(
               packet: sent,
               notice: "Marked sent. The submitted text is now preserved in this packet.",
               problem: nil
             )
             |> push_patch(to: ~p"/correspondence/packets/#{sent.id}")}

          {:error, message} ->
            {:noreply,
             socket |> assign(problem: message, notice: nil) |> refresh_packet_preview()}
        end
    end
  end

  def handle_event("record_response", _, %{assigns: %{packet: nil}} = socket),
    do: {:noreply, assign(socket, problem: "Open a sent packet before recording its reply.")}

  def handle_event("record_response", %{"response" => attrs}, socket) do
    packet = socket.assigns.packet

    accepted_ids =
      if attrs["status"] == "accepted",
        do:
          Enum.filter(List.wrap(attrs["accepted_piece_ids"]), &(&1 in response_piece_ids(packet))),
        else: []

    status = attrs["status"]
    location = socket.assigns.location

    result =
      if response_open?(packet) and status in ["accepted", "declined", "withdrawn"] do
        Correspondence.respond(
          location,
          packet.id,
          packet.token,
          status,
          attrs["notes"],
          attrs["date"],
          accepted_ids
        )
      else
        Correspondence.correct_status(
          location,
          packet.id,
          packet.token,
          status,
          attrs["notes"],
          attrs["date"],
          accepted_ids
        )
      end

    case result do
      {:ok, updated} ->
        {:noreply,
         assign(socket,
           packet: updated,
           overlap: packet_overlaps(socket.assigns.location, updated),
           notice: "Packet status saved.",
           problem: nil
         )}

      {:error, message} ->
        {:noreply, assign(socket, problem: message, notice: nil)}
    end
  end

  def handle_event("record_response", _, socket), do: {:noreply, socket}

  def handle_event("validate_journal", %{"journal" => attrs}, socket),
    do: {:noreply, assign(socket, form: attrs)}

  def handle_event("validate_packet", %{"packet" => attrs}, socket),
    do:
      {:noreply, assign(socket, form: Map.merge(socket.assigns.form, packet_form_changes(attrs)))}

  defp calendar_rule(%{"repeat_frequency" => "none"}), do: {:ok, nil}

  defp calendar_rule(form) do
    with {interval, ""} <- Integer.parse(form["repeat_interval"] || "1") do
      rule = %{
        "frequency" => form["repeat_frequency"],
        "interval" => interval,
        "until" => if(form["repeat_until"] in [nil, ""], do: nil, else: form["repeat_until"]),
        "excluded_dates" =>
          String.split(form["repeat_excluded_dates"] || "", ~r/[\s,]+/, trim: true)
      }

      rule =
        if form["repeat_frequency"] == "monthly" and
             (form["repeat_weekday"] not in [nil, ""] or
                form["repeat_week_of_month"] not in [nil, ""]),
           do:
             rule
             |> Map.put("weekday", form["repeat_weekday"])
             |> Map.put(
               "week_of_month",
               case Integer.parse(form["repeat_week_of_month"] || "") do
                 {week, ""} -> week
                 _ -> nil
               end
             ),
           else: rule

      Recurrence.validate(rule, form["date"])
    else
      _ -> {:error, "Choose a whole-number repeat interval between 1 and 100."}
    end
  end

  defp decode_packet_destination(%{"funding_id" => _} = attrs), do: attrs

  defp decode_packet_destination(%{"journal_id" => destination} = attrs) do
    selected =
      case destination do
        "school" ->
          %{"school_name" => attrs["school_name"] || "", "funding_id" => "", "journal_id" => ""}

        "funding:" <> id ->
          %{"funding_id" => id, "journal_id" => ""}

        id ->
          %{"funding_id" => "", "journal_id" => id}
      end

    Map.merge(attrs, Map.put_new(selected, "school_name", nil))
  end

  defp decode_packet_destination(attrs), do: attrs

  defp packet_form_changes(attrs) do
    attrs = decode_packet_destination(attrs)

    for key <- [
          :title,
          :journal_id,
          :school_name,
          :funding_id,
          :application_text,
          :piece_ids,
          :preparation_notes,
          :cover_letter,
          :cover_letter_piece_id
        ],
        Map.has_key?(attrs, Atom.to_string(key)),
        into: %{},
        do: {key, attrs[Atom.to_string(key)]}
  end

  defp packet_attrs(form) do
    attrs =
      Map.take(form, [
        :title,
        :journal_id,
        :school_name,
        :funding_id,
        :application_text,
        :piece_ids,
        :preparation_notes,
        :cover_letter,
        :cover_letter_piece_id
      ])

    if attrs[:cover_letter_piece_id] not in [nil, ""],
      do: Map.put(attrs, :cover_letter, nil),
      else: attrs
  end

  defp reviewed_packet_sources(assigns) do
    %{
      piece_tokens: Map.new(assigns.packet_preview, &{&1.id, Map.get(&1, :token)}),
      cover_letter_piece_token:
        assigns.cover_letter_preview && Map.get(assigns.cover_letter_preview, :token)
    }
  end

  defp assign_json_export(socket, {:ok, json}, label),
    do: assign(socket, json_export: json, json_export_label: label, problem: nil)

  defp assign_json_export(socket, {:error, message}, _label),
    do: assign(socket, json_export: nil, json_export_label: nil, problem: message)

  defp import_problem(reason) when is_binary(reason), do: reason
  defp import_problem(_), do: "The uploaded file could not be read. Choose it again."

  defp move(list, nil, _), do: list
  defp move(list, from, to) when from == to, do: list

  defp move(list, from, to)
       when from >= 0 and from < length(list) and to >= 0 and to < length(list) do
    item = Enum.at(list, from)
    list |> List.delete_at(from) |> List.insert_at(to, item)
  end

  defp move(list, _, _), do: list

  defp empty_overview, do: %{journals: [], packets: [], pieces: []}

  defp packet_overlaps(location, packet) do
    ids =
      if packet.accepted_piece_ids == [], do: packet.piece_ids, else: packet.accepted_piece_ids

    overlap_rows(location, ids, packet.id)
  end

  defp overlap_rows(location, ids, except_id) do
    case Correspondence.overlap(location, ids, except_id) do
      {:ok, rows} -> rows
      _ -> []
    end
  end

  defp save_possibility(socket, id, keep) do
    journal = socket.assigns.journal

    if journal do
      case Correspondence.set_possible_piece(
             socket.assigns.location,
             journal.id,
             journal.token,
             id,
             keep
           ) do
        {:ok, saved} ->
          {:noreply, assign(socket, journal: saved, notice: "Possibility saved.", problem: nil)}

        {:error, message} ->
          {:noreply, assign(socket, problem: message, notice: nil)}
      end
    else
      {:noreply, assign(socket, problem: "Open a place before saving a possibility.")}
    end
  end

  defp journal_defaults,
    do: %{
      name: "",
      website: "",
      submission_url: "",
      interests: "",
      description: "",
      icon_url: "",
      keywords: "",
      reach: "unknown",
      reach_note: "",
      guidelines: "",
      windows: "",
      fee: "",
      simultaneous_policy: "unknown",
      response_expectation: "",
      notes: "",
      inactive: false,
      impression: "unmarked",
      verified: false
    }

  defp packet_defaults,
    do: %{
      title: "Untitled packet",
      journal_id: "",
      school_name: nil,
      funding_id: "",
      application_text: "",
      piece_ids: [],
      preparation_notes: "",
      cover_letter: "",
      cover_letter_piece_id: nil,
      status: "preparing"
    }

  defp previous_packet(_location, nil), do: nil

  defp previous_packet(location, id) do
    case Correspondence.packet(location, id) do
      {:ok, previous} -> previous
      _ -> nil
    end
  end

  defp packet_defaults_from(_overview, _params, previous) when is_map(previous) do
    %{
      packet_defaults()
      | title: (previous.title || "Untitled packet") <> " — revised",
        journal_id: "",
        funding_id: previous.funding_id,
        application_text: previous.application_text,
        piece_ids: previous.piece_ids,
        cover_letter: previous.cover_letter,
        cover_letter_piece_id: Map.get(previous, :cover_letter_piece_id)
    }
  end

  defp packet_defaults_from(overview, params, nil) do
    case Enum.find(overview.pieces, &(&1.id == params["piece"])) do
      nil -> packet_defaults()
      piece -> %{packet_defaults() | piece_ids: [piece.id], title: Poems.display_title(piece)}
    end
  end

  # A directory link may suggest a destination, but only a saved journal is valid.
  defp packet_destination(defaults, overview, _funding, %{"journal" => id}) do
    if Enum.any?(overview.journals, &(&1.id == id)),
      do: %{defaults | journal_id: id},
      else: defaults
  end

  defp packet_destination(defaults, _overview, funding, %{"funding" => id}) do
    case Enum.find(funding, &(&1.id == id)) do
      nil -> defaults
      opportunity -> %{defaults | funding_id: id, title: opportunity.name}
    end
  end

  defp packet_destination(defaults, _overview, _funding, _params), do: defaults

  defp title_for(:home), do: "Correspondence"
  defp title_for(:collection), do: "Works"
  defp title_for(:import_journals), do: "Import Places"
  defp title_for(:journals), do: "Places"
  defp title_for(:packets), do: "Packets"
  defp title_for(:calendar), do: "Calendar"
  defp title_for(:import_calendar), do: "Import events"
  defp title_for(_), do: "Correspondence"

  defp text(value) when is_binary(value), do: value
  defp text(value) when is_atom(value), do: Atom.to_string(value)
  defp text(value), do: to_string(value)

  defp value(map, key, default \\ ""),
    do: Map.get(map, key, Map.get(map, Atom.to_string(key), default)) || default

  defp checked?(value), do: value in [true, "true", "on", 1]
  defp title(piece), do: Poems.display_title(piece)

  defp home_counts(
         %{live_action: :home, location: %{available: true}, overview: overview} = assigns
       ) do
    funding_count =
      case assigns.planning do
        {:ok, plan} -> plan.funding_count
        _ -> nil
      end

    %{
      works: length(overview.pieces),
      places: length(overview.journals),
      funding: funding_count,
      packets: length(overview.packets)
    }
  end

  defp home_counts(_assigns), do: %{}

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :funding_section?, assigns.live_action in @funding_actions)

    ~H"""
    <CorrespondenceWorkspace.workspace
      flash={@flash}
      appearance_light?={@correspondence_light?}
      appearance_color={@correspondence_color}
      live_action={@live_action}
      counts={home_counts(assigns)}
      still_path={@still_path}
      places_path={places_path(@places_filters)}
      funding_section?={@funding_section?}
      problem={@problem}
      notice={@notice}
      next_target={@next_target}
      related_tasks={@related_tasks}
    >
      <CorrespondenceHome.home
        :if={@live_action == :home && @location.configured && @location.available}
        icons={@place_icons}
        overview={@overview}
        planning={@planning}
        upcoming_events={@upcoming_events}
        tasks={@dashboard_tasks}
        events_problem={@events_problem}
      />

      <section
        :if={@funding_section? && @location.configured && @location.available}
        class="corr-page"
      >
        <CorrespondenceFunding.directory
          :if={@live_action == :funding}
          opportunities={@funding_opportunities}
          filters={@funding_filters}
          today={@funding_today}
          json_export={@json_export}
        />
        <CorrespondenceFunding.applications
          :if={@live_action == :funding_applications}
          applications={@funding_applications}
          filter={@funding_application_filter}
        />
        <CorrespondenceFunding.editor
          :if={@live_action in [:new_funding, :funding_opportunity] && @funding_form}
          filters={@funding_filters}
          opportunity={@funding_opportunity}
          packets={funding_packets(@overview, @funding_opportunity)}
          applications={@funding_applications}
          form={@funding_form}
          today={@funding_today}
        />
        <CorrespondenceFunding.import_page
          :if={@live_action == :import_funding}
          upload={@uploads.funding}
          plan={@funding_import_plan}
          result={@funding_import_result}
        />
      </section>

      <section
        :if={@live_action == :calendar && @location.configured && @location.available}
        class="corr-page"
      >
        <CorrespondenceCalendar.page
          events={calendar_occurrences(assigns)}
          tasks={@calendar_tasks}
          today={@calendar_today}
          month={@calendar_month}
          selected_date={@calendar_selected}
          query={@calendar_query}
          include_cancelled={@calendar_cancelled}
          include_hidden={@calendar_hidden}
          view={@calendar_view}
          range={@calendar_range}
          page={@calendar_page}
          source={@calendar_source}
          nearby_windows={@calendar_nearby_windows}
          reading_periods={@reading_periods}
          reading_periods_problem={@reading_periods_problem}
          json_export={@json_export}
          json_export_label={@json_export_label}
        />
      </section>
      <section
        :if={@live_action == :import_calendar && @location.configured && @location.available}
        class="corr-page"
      >
        <StillWeb.CalendarImport.page
          upload={@uploads.events}
          plan={@calendar_import_plan}
          result={@calendar_import_result}
        />
      </section>

      <section
        :if={
          @live_action in [:new_calendar_event, :edit_calendar_event] && @location.configured &&
            @location.available && @calendar_event_form != %{}
        }
        class="corr-page"
      >
        <StillWeb.CalendarEventEditor.page form={@calendar_event_form} event={@calendar_event} />
      </section>

      <section
        :if={@live_action == :collection && @location.configured && @location.available}
        class="corr-page"
      >
        <CorrespondenceDirectories.works works={@works_directory} />
      </section>

      <CorrespondenceWork.detail
        :if={@live_action == :piece && @piece}
        works_path={directory_path(:collection, @works_directory.filters)}
        piece={@piece}
        submission_focus={@submission_focus}
        places={Correspondence.places_to_consider(@overview.journals, @piece)}
        revisions={@revisions}
        history={@history}
        proof_sources={@proof_sources}
        comparison={@comparison}
        proof_problem={@proof_problem}
        proof_plain={@proof_plain}
      />
      <section
        :if={@live_action == :journals && @location.configured && @location.available}
        class="corr-page"
      >
        <CorrespondencePlaces.directory
          directory={@places_directory}
          icons={@place_icons}
          json_export={@json_export}
        />
      </section>
      <section
        :if={@live_action == :import_journals && @location.configured && @location.available}
        class="corr-page"
      >
        <CorrespondenceImport.page
          upload={@uploads.places}
          plan={@import_plan}
          result={@import_result}
        />
      </section>
      <section :if={@live_action == :journal && @journal} class="corr-page">
        <CorrespondencePlaces.details
          directory_path={places_path(@places_filters)}
          icon={Map.get(@place_icons, @journal.id)}
          journal={@journal}
          packets={@journal_packets}
          pieces={@overview.pieces}
          form={@form}
        />
      </section>
      <section
        :if={@live_action == :new_journal && @location.configured && @location.available}
        class="corr-page"
      >
        <CorrespondencePlaces.editor form={@form} />
      </section>

      <section
        :if={@live_action == :packets && @location.configured && @location.available}
        class="corr-page"
      >
        <CorrespondenceDirectories.packets packets={@packets_directory} />
      </section>

      <section
        :if={@live_action in [:new_packet, :packet] && (@packet || @live_action == :new_packet)}
        class="corr-page editorial-packet-page"
      >
        <div class="corr-breadcrumb">
          <.link patch={directory_path(:packets, @packets_directory.filters)}>← Packets</.link>
          <StillWeb.NextLinks.related :if={@next_target} target={@next_target} tasks={@related_tasks} />
        </div>
        <div class="corr-page-heading">
          <div class="corr-packet-heading-copy">
            <h1>{if @packet, do: @packet.title, else: "New packet"}</h1>
            <p :if={@packet} class="corr-meta">
              {if Map.get(@packet, :snapshot),
                do: @packet.snapshot.journal_name,
                else:
                  if(@journal,
                    do: @journal.name,
                    else: @packet.journal_name || "No destination chosen"
                  )} · {length(@packet.piece_ids)} {plural(length(@packet.piece_ids), "poem", "poems")} · {packet_status_label(
                @packet
              )}
            </p>
          </div>
          <button
            :if={!@packet || @packet.status == "preparing"}
            type="submit"
            form="packet-form"
            id="packet-save"
            class={[
              "corr-button corr-packet-save",
              packet_needs_save?(@form, @packet, @packet_preview, @cover_letter_preview) &&
                "has-changes"
            ]}
            disabled={!packet_needs_save?(@form, @packet, @packet_preview, @cover_letter_preview)}
            phx-disable-with="Saving…"
          >{cond do
            is_nil(@packet) ->
              "Save packet"

            packet_needs_save?(@form, @packet, @packet_preview, @cover_letter_preview) ->
              "Save changes"

            true ->
              "Packet saved"
          end}</button>
        </div>
        <div class={"corr-packet-grid #{if @packet && Map.get(@packet, :snapshot), do: "is-sent", else: ""}"}>
          <section
            :if={!@packet || @packet.status == "preparing"}
            class="editorial-packet-library"
            aria-label="Choose writing"
          >
            <div class="corr-section-heading">
              <h2>The pieces</h2><.link
                :if={!@packet || @packet.status == "preparing"}
                patch={~p"/correspondence/writing"}
                class="corr-text-link"
              >Choose from Works →</.link>
            </div>
            <form
              id="packet-writing-search"
              phx-change="packet_search"
              class="corr-search editorial-packet-search"
              aria-label="Search packet writing"
            >
              <input
                name="search"
                value={@packet_search}
                aria-label="Find writing for this packet"
                placeholder="Find a title or line…"
              />
              <select
                :if={map_size(@packet_tags) > 0}
                name="tag"
                aria-label="Filter marked works by tag"
              >
                <option value="">All tags</option>
                <option
                  :for={tag <- Enum.sort_by(Map.keys(@packet_tags), &String.downcase/1)}
                  value={tag}
                  selected={@packet_tag == tag}
                >
                  {tag}
                </option>
              </select>
            </form>

            <% choices = filtered_pieces(@overview.pieces, @packet_search, @packet_tags[@packet_tag]) %>
            <% placements = Correspondence.packet_placements(@overview, @packet && @packet.id) %>
            <div
              :if={!@packet || @packet.status == "preparing"}
              class="corr-piece-select"
              tabindex="0"
              aria-label="Saved writing to choose from"
            >
              <article
                :for={piece <- choices}
                id={"packet-choice-#{piece.id}"}
                class="corr-select-row"
              >
                <div>
                  <.link patch={~p"/correspondence/writing/#{piece.id}"} class="corr-work-title">{title(
                    piece
                  )}</.link><p>{Still.Writing.Search.opening_preview(piece.body, title(piece))}</p>
                  <ul
                    :if={Map.has_key?(placements, piece.id)}
                    class="packet-piece-placements"
                    aria-label="Other packets"
                  >
                    <li :for={placement <- placements[piece.id]}>
                      <strong class={
                        if placement.status in ["In preparation", "Awaiting reply"],
                          do: "packet-placement-active"
                      }>
                        {placement.status}
                      </strong>
                      <span>{placement.destination}</span>
                      <span>{placement.title}</span>
                    </li>
                  </ul>
                </div><button
                  type="button"
                  phx-click="toggle_piece"
                  phx-value-id={piece.id}
                  class={if piece.id in (@form[:piece_ids] || []), do: "selected", else: nil}
                >{if piece.id in (@form[:piece_ids] || []), do: "Added ✓", else: "Add +"}</button>
              </article>
            </div>
            <p :if={choices == []} class="corr-empty-side">
              No marked works match. Mark a piece in Write or try another search.
            </p>
          </section>
          <section class="editorial-packet-manuscript" aria-label="Packet manuscript">
            <div
              :if={!@packet || @packet.status == "preparing"}
              class="corr-section-heading ordered"
            >
              <h2>In this order</h2><span>{length(@form[:piece_ids] || [])} {plural(
                length(@form[:piece_ids] || []),
                "piece",
                "pieces"
              )}</span>
            </div>
            <div :if={!@packet || @packet.status == "preparing"} class="corr-ordered">
              <div
                :for={{id, index} <- Enum.with_index(@form[:piece_ids] || [], 1)}
                class="corr-ordered-row"
              >
                <span>{String.pad_leading(to_string(index), 2, "0")}</span><strong>{piece_name(
                  @overview.pieces,
                  id
                )}</strong><button
                  type="button"
                  phx-click="move_piece"
                  phx-value-id={id}
                  phx-value-direction="up"
                  aria-label="Move up"
                >↑</button><button
                  type="button"
                  phx-click="move_piece"
                  phx-value-id={id}
                  phx-value-direction="down"
                  aria-label="Move down"
                >↓</button><button
                  type="button"
                  phx-click="toggle_piece"
                  phx-value-id={id}
                  aria-label="Remove"
                >×</button>
              </div><p :if={(@form[:piece_ids] || []) == []} class="corr-empty">
                Add a saved piece to begin.
              </p>
            </div>
            <div
              :if={!@packet || @packet.status == "preparing"}
              id="packet-preview"
              class="editorial-packet-preview"
            >
              <div class="corr-section-heading">
                <h2>The manuscript</h2><button
                  type="button"
                  phx-click="refresh_packet_preview"
                  class="corr-small-link"
                >Refresh saved text</button>
              </div>
              <p
                :if={
                  @packet && packet_review_needed?(@packet, @packet_preview, @cover_letter_preview)
                }
                class="corr-unsaved-note"
                id="packet-review-needed"
                role="status"
              >
                Saved writing has changed: {packet_changed_names(
                  @packet,
                  @packet_preview,
                  @cover_letter_preview
                )}.
                Review the current manuscript and cover letter, then choose Save changes at the top of this packet before marking it sent.
              </p>
              <p :if={@packet_preview_problem} class="corr-message error" role="alert">
                {@packet_preview_problem}
              </p>
              <article
                :for={piece <- @packet_preview}
                class="editorial-packet-sheet"
              >
                <pre>{manuscript_text(piece)}</pre>
                <div class="packet-sheet-actions">
                  <button
                    type="button"
                    phx-click="edit_packet_piece"
                    phx-value-id={piece.id}
                    class="corr-small-link"
                  >Edit</button><.link
                    patch={~p"/correspondence/writing/#{piece.id}"}
                    class="corr-small-link"
                  >Work &amp; history →</.link>
                </div>
              </article>
              <p :if={(@form[:piece_ids] || []) == []} class="corr-empty-side">
                The selected work will appear here, in manuscript order.
              </p>
            </div>
            <div :if={@packet && Map.get(@packet, :snapshot)} class="corr-snapshot">
              <span class="corr-kicker">SUBMITTED VERSION · {date(@packet.snapshot.date)}</span><p>
                This packet holds its own copy of the text it carried. Later revisions to the saved writing do not change it.
              </p>
              <details :for={sent_piece <- @packet.snapshot.pieces} class="corr-version" open>
                <summary>Read “{sent_piece.title}” exactly as sent</summary><pre>{sent_piece.body}</pre>
                <.link
                  patch={~p"/correspondence/writing/#{sent_piece.id}"}
                  class="corr-small-link"
                >Open current work and history →</.link>
              </details>
              <.link
                href={~p"/correspondence/packets/#{@packet.id}/export/txt"}
                class="corr-text-link"
              >Download plain text →</.link><span> · </span><.link
                href={~p"/correspondence/packets/#{@packet.id}/export/docx"}
                class="corr-text-link"
              >Download DOCX</.link>
            </div>
          </section><aside class="corr-destination-panel">
            <div :if={@packet && @packet.status != "preparing"} class="corr-response">
              <h2>Packet status</h2>
              <p class="corr-meta">Current status · {packet_status_label(@packet)}</p>
              <.form id="response-form" for={%{}} as={:response} phx-submit="record_response">
                <label>
                  Change status
                  <select id={"packet-status-#{@packet.token}"} name="response[status]" required>
                    <option value="" selected>Choose a status</option>
                    <option
                      :for={{label, status} <- packet_status_options(@packet)}
                      value={status}
                    >
                      {label}
                    </option>
                  </select>
                </label>
                <label>Date<input type="date" name="response[date]" value={today()} /></label>
                <label>Notes (optional)<textarea name="response[notes]" rows="3"></textarea></label>
                <div :if={response_piece_ids(@packet) != []} class="corr-accepted-list">
                  <span class="corr-kicker">IF ACCEPTED, WHICH PIECES?</span><input
                    type="hidden"
                    name="response[accepted_piece_ids][]"
                    value=""
                  /><label :for={id <- response_piece_ids(@packet)} class="corr-check"><input
                    type="checkbox"
                    name="response[accepted_piece_ids][]"
                    value={id}
                    checked={
                      response_open?(@packet) || @packet.accepted_piece_ids == [] ||
                        id in @packet.accepted_piece_ids
                    }
                  /> {piece_name(@overview.pieces, id)}</label>
                </div>
                <button type="submit" class="corr-button">Save status</button>
              </.form>
            </div>
            <h2>Packet details</h2>
            <.form
              :if={!@packet || @packet.status == "preparing"}
              id="packet-form"
              for={%{}}
              as={:packet}
              phx-submit="save_packet"
              phx-change="set_packet_journal"
              class="corr-packet-form"
            >
              <label>Packet title<input
                name="packet[title]"
                value={value(@form, :title, "Untitled packet")}
              /></label>
              <label>
                Destination · optional while preparing
                <select name="packet[journal_id]">
                  <option value="">
                    Choose later
                  </option>
                  <option value="school" selected={is_binary(@form[:school_name])}>
                    Graduate school
                  </option>
                  <optgroup label="Journals">
                    <option
                      :for={journal <- @overview.journals}
                      :if={
                        Correspondence.active_journal?(journal) || journal.id == @form[:journal_id]
                      }
                      value={journal.id}
                      disabled={journal.inactive}
                      selected={@form[:journal_id] == journal.id}
                    >
                      {journal.name}{if journal.inactive, do: " (inactive)", else: ""}
                    </option>
                  </optgroup>
                  <optgroup label="Funding opportunities">
                    <option
                      :for={opportunity <- @funding_choices}
                      value={"funding:" <> opportunity.id}
                      selected={@form[:funding_id] == opportunity.id}
                    >
                      {opportunity.name}
                    </option>
                  </optgroup>
                </select>
              </label>
              <label :if={is_binary(@form[:school_name])}>
                School or program
                <input
                  name="packet[school_name]"
                  value={@form[:school_name]}
                  maxlength="200"
                  placeholder="You can name it later"
                />
              </label>
              <p :if={@journal} class="corr-guideline">
                <b>{policy_label(@journal.simultaneous_policy)}</b><br />{value(
                  @journal,
                  :guidelines
                )}<br /><span :if={!checked?(@journal.verified)}>Personal notes · not verified</span><span :if={
                  checked?(@journal.verified)
                }>Marked source-checked by you</span>
              </p>
              <.link patch={~p"/correspondence/journals/new"} class="corr-small-link">Add a place you saved →</.link>
              <label :if={@form[:funding_id] not in [nil, ""]}>
                Application materials <textarea
                  name="packet[application_text]"
                  rows="7"
                  placeholder="Requirements and answers to submit"
                >{@form[:application_text]}</textarea>
              </label>
              <label :if={!@packet}>Submission notes<textarea
                name="packet[preparation_notes]"
                rows="4"
              >{value(@form, :preparation_notes)}</textarea></label>
              <details
                class="packet-cover-letter"
                aria-label="Cover letter"
                open={
                  @cover_letter_problem != nil || @cover_letter_preview != nil ||
                    @form[:cover_letter] not in [nil, ""] || @cover_letter_choices != []
                }
              >
                <summary>Cover letter</summary>
                <button type="button" phx-click="choose_cover_letter" class="corr-small-link">Choose saved writing…</button>
                <label :if={@cover_letter_choices != [] || value(@form, :cover_letter_piece_id) != ""}>
                  Saved writing
                  <select id="packet-cover-letter" name="packet[cover_letter_piece_id]">
                    <option value="">Use the draft below</option>
                    <option
                      :if={
                        value(@form, :cover_letter_piece_id) != "" &&
                          !Enum.any?(
                            @cover_letter_choices,
                            &(&1.id == value(@form, :cover_letter_piece_id))
                          )
                      }
                      value={value(@form, :cover_letter_piece_id)}
                      selected
                    >
                      {if @cover_letter_preview,
                        do: @cover_letter_preview.title,
                        else: "Linked writing unavailable"}
                    </option>
                    <option
                      :for={piece <- @cover_letter_choices}
                      value={piece.id}
                      selected={value(@form, :cover_letter_piece_id) == piece.id}
                    >
                      {title(piece)} · {piece.relative_path}
                    </option>
                  </select>
                </label>
                <p class="corr-meta">
                  Saved writing can be a scratch page. It doesn't need to be marked for Correspondence.
                </p>
                <p :if={@cover_letter_problem} class="corr-message error" role="alert">
                  {@cover_letter_problem}
                </p>
                <div :if={@cover_letter_preview} id="packet-letter-preview">
                  <pre>{@cover_letter_preview.body}</pre>
                  <StillWeb.CopyText.copy_text
                    id="copy-packet-cover-letter"
                    body={@cover_letter_preview.body}
                    title_in_body={true}
                  />
                  <button
                    type="button"
                    phx-click="edit_packet_piece"
                    phx-value-id={value(@form, :cover_letter_piece_id)}
                    class="corr-small-link"
                  >Edit cover letter</button>
                </div>
                <label :if={value(@form, :cover_letter_piece_id) == ""}>Or write a draft here<textarea
                  name="packet[cover_letter]"
                  rows="6"
                >{value(@form, :cover_letter)}</textarea></label>
              </details>
            </.form>
            <div
              :for={opportunity <- @funding_choices}
              :if={opportunity.id == @form[:funding_id]}
              class="corr-journal-detail"
            >
              <.link patch={~p"/correspondence/funding/#{opportunity.id}"}>
                {opportunity.name} details
              </.link>
              <a
                :if={valid_web_url?(opportunity.application_url)}
                href={opportunity.application_url}
                target="_blank"
                rel="noopener noreferrer"
              >Open application page ↗</a>
            </div>
            <div :if={@packet && Map.get(@packet, :snapshot)} class="corr-journal-detail">
              <span class="corr-kicker">DESTINATION</span>
              <p>
                <strong>{@packet.snapshot.journal_name}</strong>
              </p>
              <p :if={@journal && @journal.guidelines}>{@journal.guidelines}</p>
              <p :if={@journal && @journal.simultaneous_policy}>
                <b>{policy_label(@journal.simultaneous_policy)}</b>
              </p>
              <p :if={@journal && valid_web_url?(@journal.submission_url)}>
                Actual submission page:
                <a href={@journal.submission_url} target="_blank" rel="noopener noreferrer">Open journal submission page ↗</a>
              </p>
              <p :if={@journal && !valid_web_url?(@journal.submission_url)}>
                No submission URL is saved for this place.
              </p>
              <p :if={!@journal && !@packet.funding_id && !@packet.school_name}>
                The saved journal details are unavailable.
              </p>
            </div>
            <div :if={@packet && @packet.status != "preparing"} class="corr-readonly-packet">
              <span class="corr-kicker">COVER LETTER AS SENT</span><pre>{value(@packet, :cover_letter, "No cover letter recorded.")}</pre>
              <StillWeb.CopyText.copy_text
                :if={@packet.cover_letter not in [nil, ""]}
                id="copy-sent-cover-letter"
                body={@packet.cover_letter}
                title_in_body={true}
              />
              <section :if={@packet.snapshot[:application_text]}>
                <h3>Application materials as sent</h3>
                <pre>{@packet.snapshot.application_text}</pre>
              </section>
              <p :if={@packet.snapshot[:confirmation]}>
                Submission confirmation · {@packet.snapshot.confirmation}
              </p>
              <div class="corr-packet-timeline">
                <h3>Its journey</h3><article
                  :for={event <- Enum.reverse(@packet.events || [])}
                  class="corr-event"
                >
                  <span>{event_label(event, @packet)} · {date(event.date)}</span><p :if={event.note}>
                    {event.note}
                  </p>
                </article>
              </div>
            </div>
            <p :if={
              (!@packet || @packet.status == "preparing") && @journal &&
                valid_web_url?(@journal.submission_url)
            }>
              <a
                href={@journal.submission_url}
                target="_blank"
                rel="noopener noreferrer"
                class="corr-small-link"
              >Open submission page ↗</a>
            </p>
            <section :if={@packet} class="corr-packet-export" aria-label="Export packet">
              <h2>Submission copy</h2>
              <p class="corr-meta">
                A clean manuscript, one poem starting on each page. Cover letters and private notes stay here.
              </p>
              <button
                type="button"
                class="corr-button"
                phx-click="export_packet_pdf"
                disabled={@pdf_exporting? || packet_unsaved?(@form, @packet)}
              >
                {if @pdf_exporting?, do: "Preparing PDF…", else: "Save as PDF"}
              </button>
              <p :if={@packet_export_notice} role="status" class="corr-meta">
                {@packet_export_notice}
              </p>
              <button
                :if={@last_packet_export}
                type="button"
                class="corr-small-link"
                phx-click="reveal_packet_export"
              >Show PDF in Finder</button>
            </section>
            <p :if={@packet && packet_unsaved?(@form, @packet)} class="corr-unsaved-note">
              This packet has unsaved changes. Save it before exporting or marking it sent.
            </p>
            <p :if={!@packet} class="corr-unsaved-note">
              Save this packet draft to keep the selected pieces, their order, and your notes.
            </p>
            <div
              :if={@packet && !Map.get(@packet, :snapshot) && !packet_unsaved?(@form, @packet)}
              class="corr-snapshot"
            >
              <span class="corr-kicker">REVIEW THE MANUSCRIPT</span><p>
                Export the prepared packet to read it as a submission copy.
              </p><.link
                href={~p"/correspondence/packets/#{@packet.id}/export/txt"}
                class="corr-text-link"
              >Download plain text →</.link><span> · </span><.link
                href={~p"/correspondence/packets/#{@packet.id}/export/docx"}
                class="corr-text-link"
              >Download DOCX</.link>
            </div>
            <div :if={@overlap != []} class="corr-overlap" role="note">
              <b>{if @packet && @packet.accepted_piece_ids != [],
                do: "Review other outstanding submissions",
                else: "Some pieces are already away."}</b>
              <p :if={@packet && @packet.accepted_piece_ids != []}>
                Accepted work may need withdrawal elsewhere. Still has not contacted anyone.
              </p><p :for={item <- @overlap}>
                {piece_name(@overview.pieces, item.piece_id)} is with {overlap_journal_name(item)}. Check the destination’s simultaneous-submission rules before proceeding.
              </p>
            </div>
            <form
              :if={@packet && @packet.status == "preparing"}
              phx-submit="submit_packet"
              class="corr-send-form"
            >
              <label>Submission date<input type="date" name="date" value={today()} required /></label>
              <label :if={@packet.funding_id}>Confirmation · optional<input name="confirmation" /></label>
              <button
                class="corr-button"
                type="submit"
              >Mark as sent <span>→</span></button><small>This records the packet here. Send it separately through the destination’s submission process.</small>
            </form>
            <button
              :if={@packet}
              type="button"
              id="duplicate-packet"
              phx-click="duplicate_packet"
              class="corr-text-link"
            >Duplicate for another submission</button>
          </aside>
          <section
            :if={@packet && @packet_notes}
            class="corr-submission-notes"
            aria-label="Submission notes"
          >
            <h2>Submission notes</h2>
            <p class="corr-meta">
              Your private notes, editable even after sending. These stay out of the manuscript and PDF.
            </p>
            <div
              id={"packet-notes-#{@packet.id}"}
              phx-update="ignore"
              data-packet-notes
            >
              <label for="packet-notes-body" class="sr-only">Submission notes</label>
              <textarea
                id="packet-notes-body"
                rows="12"
                phx-hook="PacketNotes"
                data-packet-id={@packet.id}
                data-scope={@location.scope}
                data-token={@packet_notes.token || ""}
                data-persisted={@packet_notes.body}
              >{@packet_notes.body}</textarea>
              <p data-notes-status role="status" class="corr-meta">Saved notes</p>
              <button type="button" data-notes-save class="corr-button">Save notes</button>
              <button type="button" data-notes-restore class="corr-small-link" hidden>Restore local notes</button>
            </div>
          </section>
        </div>
      </section>
    </CorrespondenceWorkspace.workspace>
    """
  end

  defp filtered_pieces(pieces, search, tagged_ids) do
    pieces = if tagged_ids, do: Enum.filter(pieces, &(&1.id in tagged_ids)), else: pieces
    Correspondence.search_pieces(pieces, search)
  end

  defp overlap_journal_name(%{journal: %{name: name}}), do: name

  defp overlap_journal_name(%{packet: %{snapshot: %{journal_name: name}}}) when is_binary(name),
    do: name

  defp overlap_journal_name(_), do: "another place"

  defp packet_status_label(%{status: "accepted"} = packet) do
    if length(packet.accepted_piece_ids || []) < length(packet.piece_ids),
      do: "PARTLY ACCEPTED · AWAITING",
      else: "ACCEPTED"
  end

  defp packet_status_label(%{status: "declined", funding_id: nil}), do: "REJECTED"
  defp packet_status_label(packet), do: status_label(packet.status)

  defp packet_status_options(packet) do
    [
      {if(packet.funding_id, do: "Awarded / accepted", else: "Accepted"), "accepted"},
      {if(packet.funding_id, do: "Declined", else: "Rejected"), "declined"},
      {"Withdrawn", "withdrawn"},
      {"Awaiting response", "awaiting"},
      {"Submitted", "submitted"}
    ]
    |> Enum.reject(fn {_, status} -> status == packet.status and status != "accepted" end)
  end

  defp response_open?(%{status: status}) when status in ["submitted", "awaiting"], do: true

  defp response_open?(%{status: "accepted"} = packet),
    do: length(packet.accepted_piece_ids || []) < length(packet.piece_ids)

  defp response_open?(_), do: false

  defp response_piece_ids(%{status: "accepted", piece_ids: ids, accepted_piece_ids: accepted})
       when length(accepted) < length(ids), do: ids -- accepted

  defp response_piece_ids(%{piece_ids: ids}), do: ids

  defp packet_unsaved?(form, packet) do
    form[:school_name] != packet[:school_name] or
      Enum.any?(
        [
          :title,
          :journal_id,
          :funding_id,
          :application_text,
          :piece_ids,
          :preparation_notes,
          :cover_letter,
          :cover_letter_piece_id
        ],
        fn key ->
          (Map.get(form, key) || "") != (Map.get(packet, key) || "")
        end
      )
  end

  defp packet_review_needed?(%{status: "preparing"} = packet, pieces, letter) do
    (Enum.any?(pieces, &(Map.get(packet.piece_tokens, &1.id) != &1.token)) or
       (packet.cover_letter_piece_id && letter && packet.cover_letter_piece_token != letter.token)) ||
      false
  end

  defp packet_review_needed?(_, _, _), do: false

  defp packet_needs_save?(_form, nil, _pieces, _letter), do: true

  defp packet_needs_save?(form, packet, pieces, letter),
    do: packet_unsaved?(form, packet) or packet_review_needed?(packet, pieces, letter)

  defp packet_changed_names(packet, pieces, letter) do
    names =
      pieces
      |> Enum.filter(&(Map.get(packet.piece_tokens, &1.id) != &1.token))
      |> Enum.map(&title/1)

    names =
      if packet.cover_letter_piece_id && letter && packet.cover_letter_piece_token != letter.token,
        do: names ++ ["cover letter"],
        else: names

    Enum.join(names, ", ")
  end

  defp date(nil), do: "date not recorded"

  defp date(%Date{} = date),
    do: Elixir.Calendar.strftime(date, "%d %b %Y") |> String.replace_prefix("0", "")

  defp date(%DateTime{} = date),
    do: Elixir.Calendar.strftime(date, "%d %b %Y") |> String.replace_prefix("0", "")

  defp date(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, date_time, _offset} ->
        date(date_time)

      _ ->
        case Date.from_iso8601(value) do
          {:ok, date} -> date(date)
          _ -> value
        end
    end
  end

  defp date(_), do: "date not recorded"
  defp today, do: Date.utc_today() |> Date.to_iso8601()

  defp event_label(%{kind: "correction", status: status}, packet),
    do: "STATUS CHANGED TO " <> event_status_label(status, packet)

  defp event_label(%{status: status}, packet) when is_binary(status),
    do: event_status_label(status, packet)

  defp event_label(%{kind: "submitted"}, _), do: "SUBMITTED"
  defp event_label(_, _), do: "REPLY RECORDED"

  defp event_status_label("declined", %{funding_id: nil}), do: "REJECTED"
  defp event_status_label(status, _), do: status_label(status)

  defp valid_web_url?(value) when is_binary(value) do
    case URI.parse(value) do
      %URI{scheme: scheme, host: host} when scheme in ["http", "https"] and is_binary(host) ->
        true

      _ ->
        false
    end
  rescue
    _ -> false
  end

  defp valid_web_url?(_), do: false
  defp status_label("preparing"), do: "IN PREPARATION"
  defp status_label("submitted"), do: "SUBMITTED"
  defp status_label("awaiting"), do: "AWAITING RESPONSE"
  defp status_label("declined"), do: "DECLINED"
  defp status_label("accepted"), do: "ACCEPTED"
  defp status_label("withdrawn"), do: "WITHDRAWN"
  defp status_label(status), do: status |> text() |> String.upcase()
  defp policy_label("allowed"), do: "Simultaneous submissions allowed"
  defp policy_label("not_allowed"), do: "Simultaneous submissions not allowed"
  defp policy_label(_), do: "Simultaneous-submission policy unknown"

  defp piece_name(pieces, id),
    do:
      case(Enum.find(pieces, &(&1.id == id)),
        do: (
          nil -> "Work unavailable"
          piece -> title(piece)
        )
      )

  defp plural(1, one, _), do: one
  defp plural(_, _, many), do: many
end
