defmodule Still.Writing.SetAside do
  @moduledoc "Remember pieces for another reading without changing their text."

  import Ecto.Query
  alias Still.{LocalRecord, Repo}
  alias Still.Writing.Entry

  @kind "set_aside"

  def marked?(%Entry{} = entry) do
    {scope, key} = identity(entry)

    Repo.exists?(
      from r in LocalRecord, where: r.kind == @kind and r.scope == ^scope and r.record_key == ^key
    )
  end

  def keep_only(entries) do
    marked =
      Repo.all(from r in LocalRecord, where: r.kind == @kind, select: {r.scope, r.record_key})
      |> MapSet.new()

    Enum.filter(entries, &MapSet.member?(marked, identity(&1)))
  end

  def set(%Entry{} = entry, marked?) when is_boolean(marked?) do
    {scope, key} = identity(entry)

    case Still.Writing.get_entry(entry.id) do
      %Entry{} = current ->
        if identity(current) == {scope, key},
          do: persist(scope, key, marked?),
          else: unavailable()

      nil ->
        unavailable()
    end
  end

  defp persist(scope, key, true) do
    case Repo.insert(%LocalRecord{kind: @kind, scope: scope, record_key: key, data: %{}},
           on_conflict: :nothing,
           conflict_target: [:scope, :kind, :record_key]
         ) do
      {:ok, _} -> :ok
      {:error, _} -> {:error, "Could not set this piece aside."}
    end
  end

  defp persist(scope, key, false) do
    Repo.delete_all(
      from r in LocalRecord, where: r.kind == @kind and r.scope == ^scope and r.record_key == ^key
    )

    :ok
  end

  defp identity(%Entry{file_id: id, collection_scope: scope})
       when is_binary(id) and is_binary(scope),
       do: {scope, "file:" <> id}

  defp identity(%Entry{origin: "before", source_key: key}) when is_binary(key) and key != "",
    do: {"local", "source:" <> key}

  defp identity(%Entry{id: id}), do: {"local", "entry:#{id}"}

  defp unavailable, do: {:error, "Reopen this piece before changing Set aside."}
end
