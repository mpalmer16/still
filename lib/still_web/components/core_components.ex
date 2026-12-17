defmodule StillWeb.CoreComponents do
  @moduledoc "Shared inputs for Still's two writing surfaces."
  use Phoenix.Component

  attr :field, Phoenix.HTML.FormField, required: true
  attr :type, :string, required: true
  attr :id, :string, default: nil
  attr :class, :string, default: nil
  attr :rest, :global, include: ~w(autocomplete autofocus placeholder spellcheck)

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <textarea id={@id || @field.id} name={@field.name} class={@class} {@rest}>{Phoenix.HTML.Form.normalize_value("textarea", @field.value)}</textarea>
    """
  end

  def input(%{type: "search"} = assigns) do
    ~H"""
    <input
      type="search"
      id={@id || @field.id}
      name={@field.name}
      value={Phoenix.HTML.Form.normalize_value("search", @field.value)}
      class={@class}
      {@rest}
    />
    """
  end

  attr :entry, :any, required: true
  attr :change, :any, default: nil

  attr :tag_change, :integer, default: nil

  def set_aside_mark(assigns) do
    marked? =
      case assigns.change do
        {id, marked} when id == assigns.entry.id -> marked == "true"
        _ -> Still.Writing.SetAside.marked?(assigns.entry)
      end

    assigns =
      assign(assigns,
        marked: marked?,
        tags: Still.Writing.Tags.for_entry(assigns.entry),
        choices: Still.Writing.Tags.names()
      )

    ~H"""
    <button
      id="set-aside-piece"
      type="button"
      class="quiet-link"
      phx-click="set_aside_piece"
      phx-value-marked={to_string(!@marked)}
      aria-label="Set aside"
      aria-pressed={to_string(@marked)}
    >
      {if @marked, do: "Remove from Set aside", else: "Set aside"}
    </button>
    <div class="piece-tags">
      <button
        :for={tag <- @tags}
        type="button"
        phx-click="remove_tag"
        phx-value-piece={@entry.id}
        phx-value-tag={tag}
        aria-label={"Remove tag " <> tag}
      >{tag} ×</button>
      <details id={"piece-tags-#{@entry.id}"}>
        <summary class="quiet-link">Add tag</summary>
        <form id={"tag-form-#{@entry.id}-#{@tag_change}"} phx-submit="add_tag">
          <input type="hidden" name="piece" value={@entry.id} />
          <input
            list="tag-choices"
            name="tag"
            maxlength="80"
            required
            autocomplete="off"
            aria-label="Tag name"
            placeholder="New or existing tag"
          />
          <datalist id="tag-choices"><option :for={tag <- @choices -- @tags} value={tag}></option></datalist>
          <button type="submit" class="quiet-link">Add</button>
        </form>
      </details>
    </div>
    """
  end

  attr :marked, :boolean, required: true
  attr :piece_id, :string, required: true
  attr :submitted, :boolean, default: false
  attr :show_link, :boolean, default: true
  attr :placements, :list, default: []

  def submission_mark(assigns) do
    ~H"""
    <div class="submission-focus">
      <button
        type="button"
        id="submission-focus"
        phx-click="toggle_submission_focus"
        class="quiet-link"
        aria-pressed={to_string(@marked)}
      >
        {if @marked, do: "Marked for Correspondence", else: "Mark for Correspondence"}
      </button>
      <.packet_placements placements={@placements} />
      <.link
        :if={@show_link && @placements == [] && (@marked || @submitted)}
        navigate={"/correspondence/writing/#{@piece_id}"}
        class="quiet-link"
      >
        {if @submitted, do: "Submission history", else: "Open in Correspondence"}
      </.link>
    </div>
    """
  end

  attr :placements, :list, required: true

  def packet_placements(assigns) do
    ~H"""
    <details :if={@placements != []} class="reading-packet-status">
      <summary class="quiet-link">
        {case @placements do
          [placement] ->
            placement.status <> " · " <> placement.destination

          placements ->
            "#{length(placements)} packets · " <>
              (placements |> Enum.map(& &1.status) |> Enum.uniq() |> Enum.join(", "))
        end}
      </summary>
      <ul>
        <li :for={placement <- @placements}>
          <.link navigate={"/correspondence/packets/#{placement.id}"}>
            {placement.title || "Untitled packet"}
          </.link>
          <span> · {placement.destination} · {placement.status}</span>
        </li>
      </ul>
    </details>
    """
  end

  attr :text, :string, required: true

  def list_title(assigns) do
    assigns = assign(assigns, :words, String.split(assigns.text, ~r/(?<=:)/, trim: true))

    ~H"""
    <span class="list-title-text" phx-no-format><%= for word <- @words do %><span class="title-word">{word}</span><% end %></span>
    """
  end

  attr :text, :string, required: true
  attr :query, :string, default: ""

  def highlight(assigns) do
    assigns = assign(assigns, :parts, Still.Writing.Search.parts(assigns.text, assigns.query))

    ~H"""
    <span phx-no-format><%= for part <- @parts do %><mark :if={part.match}>{part.text}</mark><%= if !part.match do %>{part.text}<% end %><% end %></span>
    """
  end

  attr :body, :string, required: true
  attr :query, :string, default: ""
  attr :id_prefix, :string, default: nil
  attr :target_line, :integer, default: nil
  attr :start_line, :integer, default: 1
  attr :trim_terminal_line, :boolean, default: false

  def shaped_words(assigns) do
    lines = String.split(assigns.body, "\n", trim: false)

    lines =
      if assigns.trim_terminal_line && String.ends_with?(assigns.body, "\n"),
        do: Enum.drop(lines, -1),
        else: lines

    assigns = assign(assigns, :lines, Enum.with_index(lines, assigns.start_line))

    ~H"""
    <div
      :for={{line, index} <- @lines}
      id={if @id_prefix, do: "#{@id_prefix}-#{index}"}
      class="authored-line"
      data-authored-line
      data-search-target={if @target_line == index, do: "true"}
      tabindex={if @target_line == index, do: "-1"}
      style={line_indent(line)}
      phx-no-format
    ><.highlight text={line} query={@query} /></div>
    """
  end

  # The literal leading whitespace controls only how a soft wrap hangs.
  # No line is classified as a voice, branch, verse, or final passage.
  defp line_indent(line) do
    [prefix] = Regex.run(~r/^[\t ]*/, line)

    columns =
      prefix
      |> String.to_charlist()
      |> Enum.reduce(0, fn
        ?\t, column -> column + (8 - rem(column, 8))
        ?\s, column -> column + 1
      end)

    "--indent: #{columns * 0.25}em"
  end
end
