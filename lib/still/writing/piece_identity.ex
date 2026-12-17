defmodule Still.Writing.PieceIdentity do
  @moduledoc "Stable local keys for reader marks, independent of filenames."
  alias Still.Writing.Entry

  def identity(%Entry{file_id: id, collection_scope: scope})
      when is_binary(id) and is_binary(scope),
      do: {scope, "file:" <> id}

  def identity(%Entry{origin: "before", source_key: key}) when is_binary(key) and key != "",
    do: {"local", "source:" <> key}

  def identity(%Entry{id: id}), do: {"local", "entry:#{id}"}
end
