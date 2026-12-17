defmodule Still.Read do
  @moduledoc "The local book library and reading records."

  import Ecto.Query
  alias Still.{LocalRecord, Repo}
  alias Still.Read.{Archive, Epub}

  @scope "read"

  def upload_limit, do: Archive.file_limit()

  def import_error(:encrypted), do: "This EPUB contains encrypted content."
  def import_error(:size), do: "This EPUB exceeds the import limits."
  def import_error(:eacces), do: "Still could not read this EPUB. Check the file’s permissions."
  def import_error(:eperm), do: import_error(:eacces)
  def import_error(:enoent), do: "Still could not find this EPUB. Choose the file again."

  def import_error(_),
    do: "Still couldn’t open this EPUB. Choose an unencrypted EPUB with readable text."

  def import_file(path) do
    with {:ok, %{size: size}} <- File.stat(path),
         true <- size <= upload_limit(),
         {:ok, bytes} <- File.read(path),
         {:ok, data, resources} <- Epub.parse(bytes) do
      id = Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)

      Repo.transact(fn ->
        case insert("book", id, data, bytes,
               on_conflict: :nothing,
               conflict_target: [:scope, :kind, :record_key]
             ) do
          {:ok, %{id: nil}} ->
            {:ok, get(id)}

          {:ok, _} ->
            Enum.each(resources, fn {file, {type, content}} ->
              insert!("resource", id <> "/" <> file, %{"type" => type}, content)
            end)

            {:ok, get(id)}

          error ->
            error
        end
      end)
    else
      false -> {:error, :size}
      error -> error
    end
  end

  def import_pdf(path, page_count, checksum)
      when is_integer(page_count) and page_count > 0 and is_binary(checksum) do
    with {:ok, %{type: :regular}} <- pdf_file(path),
         {:ok, bytes} <- File.read(path),
         true <- byte_size(bytes) <= upload_limit(),
         <<"%PDF-", _::binary>> <- bytes,
         ^checksum <- Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) do
      data = %{
        "format" => "pdf",
        "title" => Path.basename(path, Path.extname(path)),
        "page_count" => page_count
      }

      with {:ok, _} <-
             insert("book", checksum, data, bytes,
               on_conflict: :nothing,
               conflict_target: [:scope, :kind, :record_key]
             ) do
        {:ok, get(checksum)}
      end
    else
      _ -> {:error, "Still couldn’t copy this PDF. Reopen an unlocked PDF up to 24 MB."}
    end
  end

  def import_pdf(_, _, _), do: {:error, "Choose an unlocked PDF."}

  defp pdf_file(path) do
    with {:ok, stat} <- File.stat(path),
         true <- stat.size <= upload_limit(),
         do: {:ok, stat}
  end

  def pdf_bytes(id) do
    case Repo.get_by(LocalRecord, scope: @scope, kind: "book", record_key: id) do
      %LocalRecord{data: %{"format" => "pdf"}, bytes: bytes} when is_binary(bytes) -> {:ok, bytes}
      _ -> :error
    end
  end

  def library do
    from(record in LocalRecord,
      where: record.scope == @scope and record.kind == "book",
      select: {record.record_key, record.data},
      order_by: [desc: record.id]
    )
    |> Repo.all()
    |> Enum.map(fn {id, data} -> Map.put(data, "id", id) end)
  end

  @doc "Most recently resumed book first, then the rest of the shelf in import order."
  def shelf do
    books = library()

    positions =
      Repo.all(
        from r in LocalRecord,
          where: r.scope == @scope and r.kind == "position",
          order_by: [desc: r.updated_at, desc: r.id],
          select: {r.record_key, r.data}
      )

    ids = MapSet.new(books, & &1["id"])
    current = Enum.find_value(positions, fn {id, _} -> if MapSet.member?(ids, id), do: id end)
    by_id = Map.new(positions)

    Enum.map(books, fn book ->
      position = by_id[book["id"]]

      Map.merge(book, %{
        "position" => position,
        "current" => book["id"] == current,
        "location_label" => location_label(book, position)
      })
    end)
    |> Enum.sort_by(&(!&1["current"]))
  end

  defp location_label(%{"format" => "pdf", "page_count" => total}, %{"page" => page}),
    do: "Page #{page + 1} of #{total}"

  defp location_label(%{"spine" => spine}, %{"file" => file}) do
    if index = Enum.find_index(spine, &(&1 == file)),
      do: "Section #{index + 1} of #{length(spine)}"
  end

  defp location_label(_, _), do: nil

  def get(id) do
    case from(record in LocalRecord,
           where: record.scope == @scope and record.kind == "book" and record.record_key == ^id,
           select: record.data
         )
         |> Repo.one() do
      nil -> nil
      data -> Map.put(data, "id", id)
    end
  end

  def resource(id, file) do
    key = id <> "/" <> file

    case Repo.get_by(LocalRecord, scope: @scope, kind: "resource", record_key: key) do
      %LocalRecord{bytes: bytes, data: %{"type" => type}} -> {:ok, type, bytes}
      nil -> :error
    end
  end

  def position(id) do
    case Repo.get_by(LocalRecord, scope: @scope, kind: "position", record_key: id) do
      nil -> nil
      record -> record.data
    end
  end

  def save_position(id, params) do
    with {:ok, location} <- reading_position(id, params) do
      attrs = [
        on_conflict: {:replace, [:data, :updated_at]},
        conflict_target: [:scope, :kind, :record_key]
      ]

      insert("position", id, location, nil, attrs)
    end
  end

  def annotations(id) do
    from(record in LocalRecord,
      where: record.scope == ^id and record.kind == "read_annotation",
      order_by: [desc: record.id],
      select: {record.id, record.data}
    )
    |> Repo.all()
  end

  def annotate(id, %{"kind" => kind} = params)
      when kind in ~w(bookmark favorite highlight note) do
    with {:ok, location} <- location(id, params),
         quote when is_binary(quote) <- Map.get(params, "quote", ""),
         note when is_binary(note) <- Map.get(params, "note", ""),
         true <- byte_size(quote) <= 16_000 and byte_size(note) <= 16_000,
         true <- kind != "highlight" or quote != "",
         true <- kind != "note" or String.trim(note) != "" do
      start = integer(params["start"], 0, 16_000_000)

      data =
        Map.merge(location, %{"kind" => kind, "quote" => quote, "note" => note, "start" => start})

      %LocalRecord{}
      |> LocalRecord.changeset(%{
        scope: id,
        kind: "read_annotation",
        record_key: Ecto.UUID.generate(),
        data: data
      })
      |> Repo.insert()
    else
      _ -> {:error, :annotation}
    end
  end

  def annotate(_, _), do: {:error, :annotation}

  def delete_annotation(book, id) do
    with {id, ""} <- Integer.parse(id),
         %LocalRecord{} = record <-
           Repo.get_by(LocalRecord, id: id, scope: book, kind: "read_annotation") do
      Repo.delete(record)
    else
      _ -> {:error, :annotation}
    end
  end

  defp reading_position(id, %{"page" => page}) do
    with %{"format" => "pdf", "page_count" => count} <- get(id),
         true <- is_integer(page) and page >= 0 and page < count do
      {:ok, %{"page" => page}}
    else
      _ -> {:error, :position}
    end
  end

  defp reading_position(id, params), do: location(id, params)

  defp location(id, %{"file" => file, "offset" => offset}) when is_binary(file) do
    with %{"spine" => spine} <- get(id),
         true <- file in spine,
         position when is_integer(position) <- integer(offset, 0, 1_000_000) do
      {:ok, %{"file" => file, "offset" => position}}
    else
      _ -> {:error, :position}
    end
  end

  defp location(_, _), do: {:error, :position}

  defp integer(value, low, high) when is_integer(value) and value >= low and value <= high,
    do: value

  defp integer(_, _, _), do: nil

  defp insert(kind, key, data, bytes, opts) do
    %LocalRecord{}
    |> LocalRecord.changeset(%{
      scope: @scope,
      kind: kind,
      record_key: key,
      data: data,
      bytes: bytes
    })
    |> Repo.insert(opts)
  end

  defp insert!(kind, key, data, bytes) do
    %LocalRecord{}
    |> LocalRecord.changeset(%{
      scope: @scope,
      kind: kind,
      record_key: key,
      data: data,
      bytes: bytes
    })
    |> Repo.insert!()
  end
end
