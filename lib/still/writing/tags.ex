defmodule Still.Writing.Tags do
  @moduledoc "Reusable tags stored separately from the writer's text."
  import Ecto.Query
  import Still.Writing.PieceIdentity
  alias Still.{LocalRecord, Repo, Writing}

  @kind "piece_tag"

  def names do
    scopes = ["local", Writing.Files.discovery_scope()] |> Enum.reject(&is_nil/1)
    rows(scopes) |> names_from()
  end

  def packet_choices(scope, pieces) do
    ids = MapSet.new(pieces, & &1.id)

    rows([scope])
    |> Enum.flat_map(fn
      %{"piece" => "file:" <> id, "name" => tag} ->
        if MapSet.member?(ids, id), do: [{tag, id}], else: []

      _ ->
        []
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  def by_entry(entries) do
    keys = Map.new(entries, &{identity(&1), &1.id})
    scopes = Map.keys(keys) |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

    Repo.all(
      from r in LocalRecord,
        where: r.kind == @kind and r.scope in ^scopes,
        select: {r.scope, r.data}
    )
    |> Enum.flat_map(fn {scope, data} ->
      case keys[{scope, data["piece"]}] do
        nil -> []
        id -> [{id, data["name"]}]
      end
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, names} -> {id, Enum.sort_by(names, &fold/1)} end)
  end

  def for_entry(entry) do
    {scope, key} = identity(entry)
    rows([scope]) |> Enum.filter(&(&1["piece"] == key)) |> names_from()
  end

  def filter(entries, tag) when tag in [nil, ""], do: entries

  def filter(entries, tag) do
    scopes = Enum.map(entries, &elem(identity(&1), 0)) |> Enum.uniq()

    matching =
      Repo.all(
        from r in LocalRecord,
          where: r.kind == @kind and r.scope in ^scopes,
          select: {r.scope, r.data}
      )
      |> Enum.filter(fn {_, data} -> fold(data["name"]) == fold(tag) end)
      |> MapSet.new(fn {scope, data} -> {scope, data["piece"]} end)

    Enum.filter(entries, &MapSet.member?(matching, identity(&1)))
  end

  def change(entry, action, input) when is_binary(input) do
    name = String.trim(input)
    {scope, piece} = identity(entry)

    with true <- String.length(name) in 1..80,
         %Writing.Entry{} = current <- Writing.get_entry(entry.id),
         true <- identity(current) == {scope, piece} do
      key = Jason.encode!([piece, fold(name)])

      case action do
        "add_tag" ->
          label = Enum.find(names(), name, &(fold(&1) == fold(name)))

          record = %LocalRecord{
            scope: scope,
            kind: @kind,
            record_key: key,
            data: %{"piece" => piece, "name" => label}
          }

          case Repo.insert(record,
                 on_conflict: :nothing,
                 conflict_target: [:scope, :kind, :record_key]
               ) do
            {:ok, _} -> :ok
            _ -> {:error, "Could not save this tag."}
          end

        "remove_tag" ->
          Repo.delete_all(
            from r in LocalRecord,
              where: r.scope == ^scope and r.kind == @kind and r.record_key == ^key
          )

          :ok
      end
    else
      _ -> {:error, "Reopen this piece and enter a tag of 1 to 80 characters."}
    end
  end

  defp rows(scopes),
    do:
      Repo.all(
        from r in LocalRecord, where: r.kind == @kind and r.scope in ^scopes, select: r.data
      )

  defp names_from(rows),
    do: rows |> Enum.map(& &1["name"]) |> Enum.uniq_by(&fold/1) |> Enum.sort_by(&fold/1)

  defp fold(name), do: name |> String.normalize(:nfc) |> String.downcase()
end
