defmodule StillWeb.CorrespondenceHome do
  @moduledoc "The quiet overview for correspondence packets and their history."
  use StillWeb, :html

  alias StillWeb.CalendarTime

  attr :planning, :any, default: nil
  attr :overview, :map, required: true
  attr :desk, :map, default: %{}
  attr :icons, :map, default: %{}
  attr :tasks, :list, default: []
  attr :upcoming_events, :list, default: []
  attr :events_problem, :string, default: nil

  def home(assigns) do
    packets = assigns.overview.packets || []
    pieces = Map.get(assigns.overview, :pieces, []) || []
    journals = Map.get(assigns.overview, :journals, []) || []
    preparing = preparing_packets(packets)
    awaiting = awaiting_packets(packets)
    responses = recent_responses(packets)

    assigns =
      assigns
      |> assign(:pieces, pieces)
      |> assign(:journals, journals)
      |> assign(:preparing_packets, preparing)
      |> assign(:awaiting_packets, awaiting)
      |> assign(:recent_responses, responses)
      |> assign(
        :deadlines,
        case assigns.planning do
          {:ok, plan} -> Map.get(plan, :deadlines, [])
          _ -> []
        end
      )
      |> assign(
        :upcoming_events,
        (assigns.upcoming_events || []) |> Enum.uniq_by(&(value(&1, :id) || &1)) |> Enum.take(4)
      )

    ~H"""
    <section id="correspondence-home" class="corr-home" aria-labelledby="home-heading">
      <h1 id="home-heading" class="sr-only">Correspondence</h1>

      <div class="corr-home-columns">
        <div class="corr-home-stack corr-home-agenda">
          <section class="corr-home-section" aria-labelledby="home-next-heading">
            <header class="corr-home-section-heading">
              <h2 id="home-next-heading">Next</h2>
              <.link navigate={~p"/correspondence/next"}>All Next items</.link>
            </header>
            <article :for={task <- @tasks} class="corr-home-event">
              <div :if={task.planned_on || task.due_on} class="corr-home-meta">
                <span :if={task.planned_on}>Planned {display_date(Date.to_iso8601(task.planned_on))}</span>
                <span :if={task.due_on}>{if task.planned_on, do: " · "}Due {display_date(
                  Date.to_iso8601(task.due_on)
                )}</span>
              </div>
              <h3>
                <.link navigate={~p"/correspondence/next?#{%{edit: task.id}}"}>{task.title}</.link>
              </h3>
            </article>
            <p :if={@tasks == []} class="corr-home-empty">No open Next items.</p>
          </section>

          <section
            :if={@deadlines != []}
            class="corr-home-section home-deadlines"
            aria-labelledby="closing-heading"
          >
            <header class="corr-home-section-heading">
              <h2 id="closing-heading">Closing soon</h2><span>Next 30 days</span>
            </header>
            <article :for={row <- @deadlines}>
              <.link navigate={planning_path(row)}>{row.title}</.link>
              <time datetime={Date.to_iso8601(row.closes)}>{display_date(row.closes)}</time>
            </article>
          </section>
          <section class="corr-home-section corr-home-coming-up" aria-labelledby="coming-up-heading">
            <header class="corr-home-section-heading">
              <h2 id="coming-up-heading">Coming up</h2>
              <.link patch={~p"/correspondence/calendar"}>Calendar</.link>
            </header>
            <p :if={@events_problem} class="corr-home-events-problem" role="alert">
              {@events_problem}
            </p>
            <article :for={event <- @upcoming_events} class="corr-home-event">
              <div class="corr-home-meta">
                <time datetime={value(event, :date)}>
                  {display_date(value(event, :date))} · {event_time(event)}
                </time>
              </div>
              <h3>
                <.link patch={calendar_day_path(event)}>{value(event, :title) || "Untitled event"}</.link>
              </h3>
              <p :if={has_text?(value(event, :venue))} class="corr-home-event-venue">
                {value(event, :venue)}
              </p>
              <p :if={has_text?(value(event, :recurrence_label))} class="corr-home-event-recurrence">
                {value(event, :recurrence_label)}
              </p>
            </article>
            <p :if={@upcoming_events == [] && !@events_problem} class="corr-home-empty">
              No upcoming events.
            </p>
            <div :if={@upcoming_events == [] && !@events_problem} class="corr-home-event-actions">
              <.link patch={~p"/correspondence/calendar/events/new"}>Add event</.link>
              <.link patch={~p"/correspondence/calendar/import"}>Import events</.link>
            </div>
          </section>
        </div>
        <div class="corr-home-stack corr-home-submissions">
          <section class="corr-home-section corr-home-preparing" aria-labelledby="preparing-heading">
            <header class="corr-home-section-heading">
              <h2 id="preparing-heading">Preparing</h2>
            </header>
            <article :for={packet <- @preparing_packets} class="corr-home-packet">
              <h3>
                <.link patch={~p"/correspondence/packets/#{packet.id}"}>{packet_title(packet)}</.link>
              </h3>
              <p class="corr-home-destination">
                {packet_destination_name(@journals, packet) || "No destination chosen"}
              </p>
              <p
                :if={packet_pieces(packet, Map.get(@overview, :packet_pieces, @pieces)) != []}
                class="corr-home-piece-links"
              >
                <span :for={
                  {piece, index} <-
                    Enum.with_index(
                      packet_pieces(packet, Map.get(@overview, :packet_pieces, @pieces))
                    )
                }>
                  <span :if={index > 0} aria-hidden="true"> · </span>
                  <.link patch={~p"/correspondence/writing/#{piece.id}"}>{piece_title(piece)}</.link>
                </span>
              </p>
            </article>
            <p :if={@preparing_packets == []} class="corr-home-empty">
              No packets are being prepared.
            </p>
          </section>

          <section class="corr-home-section corr-home-awaiting" aria-labelledby="awaiting-heading">
            <header class="corr-home-section-heading">
              <h2 id="awaiting-heading">Awaiting replies</h2>
              <.link patch={~p"/correspondence/packets"}>All packets</.link>
            </header>
            <article :for={packet <- @awaiting_packets} class="corr-home-packet">
              <div class="corr-home-meta">
                <span class={if !partial_acceptance?(packet), do: "sr-only"}>{active_status(packet)}</span><time>{submitted_date(
                  packet
                )}</time>
              </div>
              <h3>
                <.link patch={~p"/correspondence/packets/#{packet.id}"}>{packet_destination_name(
                  @journals,
                  packet
                ) || packet_title(packet)}</.link>
              </h3>
              <p
                :if={packet_destination_name(@journals, packet)}
                class="corr-home-packet-title"
              >
                <.link patch={~p"/correspondence/packets/#{packet.id}"}>{packet_title(packet)}</.link>
              </p>
              <p class="corr-home-piece-links">
                <span :for={
                  {piece, index} <-
                    Enum.with_index(
                      packet_pieces(packet, Map.get(@overview, :packet_pieces, @pieces))
                    )
                }>
                  <span :if={index > 0} aria-hidden="true"> · </span>
                  <.link patch={~p"/correspondence/writing/#{piece.id}"}>{piece_title(piece)}</.link>
                </span>
              </p>
            </article>
            <p :if={@awaiting_packets == []} class="corr-home-empty">
              Nothing is awaiting a reply just now.
            </p>
          </section>

          <section class="corr-home-section corr-home-history" aria-labelledby="history-heading">
            <header class="corr-home-section-heading">
              <h2 id="history-heading">Recent responses</h2>
              <.link patch={~p"/correspondence/packets"}>Packet history</.link>
            </header>
            <article
              :for={{packet, event} <- @recent_responses}
              class="corr-home-packet corr-home-response"
            >
              <div class="corr-home-meta">
                <span data-response={value(event, :status, value(packet, :status))}>{reply_status(
                  packet,
                  event
                )}</span><time>{display_date(value(event, :date))}</time>
              </div>
              <p>
                <span>{packet_destination_name(@journals, packet) || packet_title(packet)}</span>
                <span aria-hidden="true"> · </span>
                <.link patch={~p"/correspondence/packets/#{packet.id}"}>{packet_title(packet)}</.link>
              </p>
              <p :if={has_text?(value(event, :note))} class="corr-home-response-note">
                {summary_text(value(event, :note), 160)}
              </p>
            </article>
            <p :if={@recent_responses == []} class="corr-home-empty">
              Recorded responses will appear here.
            </p>
          </section>
        </div>
      </div>

      <.planning_view :if={@planning} result={@planning} />
    </section>
    """
  end

  attr :result, :any, required: true

  defp planning_view(%{result: {:error, message}} = assigns) do
    assigns = assign(assigns, :message, message)

    ~H"""
    <section class="corr-home-section" aria-labelledby="planning-heading">
      <h2 id="planning-heading">Looking ahead</h2>
      <p role="alert">{@message}</p>
    </section>
    """
  end

  defp planning_view(%{result: {:ok, plan}} = assigns) do
    assigns = assign(assigns, :plan, plan)

    ~H"""
    <details id="correspondence-planning" class="corr-home-section">
      <summary id="planning-heading">
        Looking ahead <span>Drafts, reading windows and opportunities</span>
      </summary>
      <p>
        Includes drafts, linked Next items, shortlisted places and funding marked Pursue. Show monitored also includes monitored opportunities and highlights without a priority.
      </p>
      <nav class="corr-home-actions corr-planning-controls" aria-label="Planning horizon">
        <.link
          :for={days <- [30, 60, 90]}
          patch={~p"/correspondence?#{%{days: days, monitor: @plan.monitor?}}"}
          aria-current={if days == @plan.days, do: "true"}
        >{days} days</.link>
        <.link patch={~p"/correspondence?#{%{days: @plan.days, monitor: !@plan.monitor?}}"}>{if @plan.monitor?,
          do: "Hide monitored",
          else: "Show monitored"}</.link>
      </nav>
      <div class="corr-planning-groups">
        <div :for={
          {label, rows} <- [
            {"Work on now", @plan.now},
            {"Next 30 days", @plan.near},
            {if(@plan.days == 30, do: "Open or undated", else: "Later or undated"), @plan.later}
          ]
        }>
          <h3>{label}</h3>
          <p :if={rows == []} class="corr-home-empty">Nothing selected.</p>
          <article :for={row <- rows} class="corr-home-packet">
            <.link :if={row.type != "funding_application"} patch={planning_path(row)}>{row.title}</.link>
            <.link :if={row.type == "funding_application"} navigate={planning_path(row)}>{row.title}</.link>
            <p :if={row.context} class="corr-home-destination">{row.context}</p>
            <p class="corr-home-meta">
              <span :if={row.action_on}>{row.action_label} {display_date(row.action_on)}</span>
              <span :if={row.opens && (row.opens != row.action_on || row.action_label != "Opens")}>
                Opens {display_date(row.opens)}
              </span>
              <span :if={
                row.closes &&
                  (row.closes != row.action_on || row.action_label not in ["Closes", "Deadline"])
              }>{if row.type in ["funding", "funding_application"], do: "Deadline", else: "Closes"} {display_date(
                row.closes
              )}</span>
            </p>
            <p :if={row.facts != []} class="corr-home-destination">{Enum.join(row.facts, " · ")}</p>
          </article>
        </div>
      </div>
      <div :if={Map.get(@plan, :awaiting_funding, []) != []} id="funding-awaiting-decisions">
        <h3>Funding awaiting decision</h3>
        <article :for={row <- @plan.awaiting_funding} class="corr-home-packet">
          <.link navigate={planning_path(row)}>{row.title}</.link>
          <p class="corr-home-destination">{Enum.join(row.facts, " · ")}</p>
        </article>
      </div>
    </details>
    """
  end

  defp planning_path(%{type: "funding_application", id: id}),
    do: ~p"/correspondence/funding/applications/#{id}"

  defp planning_path(%{type: "funding", id: id}), do: ~p"/correspondence/funding/#{id}"
  defp planning_path(%{type: "journal", id: id}), do: ~p"/correspondence/journals/#{id}"
  defp planning_path(%{type: "packet", id: id}), do: ~p"/correspondence/packets/#{id}"

  defp value(map, key, default \\ nil)

  defp value(map, key, default) when is_map(map),
    do: Map.get(map, key, Map.get(map, Atom.to_string(key), default)) || default

  defp value(_, _, default), do: default

  defp preparing_packets(packets) do
    packets
    |> Enum.filter(&(value(&1, :status) == "preparing"))
    |> Enum.sort_by(&sort_date(&1), :desc)
    |> Enum.take(4)
  end

  defp awaiting_packets(packets) do
    packets
    |> Enum.filter(fn packet ->
      value(packet, :status) in ["submitted", "awaiting"] or partial_acceptance?(packet)
    end)
    |> Enum.sort_by(&submitted_sort_date/1, :desc)
    |> Enum.take(5)
  end

  defp recent_responses(packets) do
    packets
    |> Enum.flat_map(fn packet ->
      packet
      |> value(:events, [])
      |> Enum.filter(&(value(&1, :kind) == "response"))
      |> Enum.map(&{packet, &1})
    end)
    |> Enum.sort_by(fn {_packet, event} -> value(event, :date, "") end, :desc)
    |> Enum.take(5)
  end

  defp partial_acceptance?(packet) do
    value(packet, :status) == "accepted" and
      length(value(packet, :accepted_piece_ids, []) || []) <
        length(value(packet, :piece_ids, []) || [])
  end

  defp active_status(packet),
    do:
      if(partial_acceptance?(packet),
        do: "Partly accepted · awaiting reply",
        else: "Awaiting reply"
      )

  defp reply_status(packet, event) do
    status = value(event, :status, value(packet, :status))

    cond do
      status == "accepted" and partial_acceptance?(packet) -> "Partly accepted"
      status == "accepted" -> "Accepted"
      status == "declined" -> "Declined"
      status == "withdrawn" -> "Withdrawn"
      true -> "Response recorded"
    end
  end

  defp packet_pieces(packet, pieces) do
    packet
    |> value(:piece_ids, [])
    |> Enum.map(fn id -> Enum.find(pieces, &(value(&1, :id) == id)) end)
    |> Enum.reject(&is_nil/1)
    |> Enum.take(3)
  end

  defp piece_title(piece), do: Still.Poems.display_title(piece)
  defp packet_title(packet), do: value(packet, :title) || "Untitled packet"

  defp packet_destination_name(journals, packet) do
    journal_name(journals, value(packet, :journal_id)) || value(packet, :journal_name)
  end

  defp journal_name(journals, id) do
    case Enum.find(journals, &(value(&1, :id) == id)) do
      nil -> nil
      journal -> value(journal, :name)
    end
  end

  defp submitted_date(packet) do
    packet
    |> value(:events, [])
    |> Enum.find(&(value(&1, :kind) == "submitted"))
    |> case do
      nil -> "Date not recorded"
      event -> display_date(value(event, :date))
    end
  end

  defp submitted_sort_date(packet) do
    packet
    |> value(:events, [])
    |> Enum.find(&(value(&1, :kind) == "submitted"))
    |> case do
      nil -> ""
      event -> value(event, :date, "")
    end
  end

  defp sort_date(packet), do: value(packet, :updated_at, "") |> to_string()

  defp event_time(event) do
    CalendarTime.format(value(event, :start_time)) || "Time not provided"
  end

  defp calendar_day_path(event) do
    date = value(event, :date, "")
    month = String.slice(date, 0, 7)
    "/correspondence/calendar?month=#{month}&date=#{date}"
  end

  defp display_date(nil), do: "Date not recorded"

  defp display_date(%Date{} = date),
    do: Calendar.strftime(date, "%d %b %Y") |> String.replace_prefix("0", "")

  defp display_date(%DateTime{} = date), do: date |> DateTime.to_date() |> display_date()

  defp display_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} ->
        display_date(date)

      _ ->
        case DateTime.from_iso8601(value) do
          {:ok, datetime, _} -> display_date(datetime)
          _ -> value
        end
    end
  end

  defp display_date(_), do: "Date not recorded"

  defp summary_text(value, max_length) when is_binary(value) do
    value = String.trim(value)

    if String.length(value) > max_length,
      do: String.slice(value, 0, max_length - 1) <> "…",
      else: value
  end

  defp summary_text(_, _), do: ""
  defp has_text?(value) when is_binary(value), do: String.trim(value) != ""
  defp has_text?(_), do: false
end
