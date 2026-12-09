defmodule Still.Read.Archive do
  @moduledoc false

  @file_limit 24 * 1024 * 1024
  @expanded_limit 96 * 1024 * 1024
  @entry_limit 16 * 1024 * 1024

  def file_limit, do: @file_limit

  def open(bytes) when byte_size(bytes) <= @file_limit do
    with {:ok, [{:zip_comment, _} | entries]} <- :zip.table(bytes),
         true <- length(entries) <= 2_000 do
      Enum.reduce_while(entries, {:ok, %{}, 0}, fn
        {:zip_file, name, info, _, offset, compressed}, {:ok, files, total} ->
          name = :unicode.characters_to_binary(name)
          size = elem(info, 1)

          cond do
            !is_binary(name) or !safe_name?(name) or Map.has_key?(files, name) ->
              {:halt, {:error, :archive}}

            size > @entry_limit or total + size > @expanded_limit ->
              {:halt, {:error, :size}}

            String.ends_with?(name, "/") and size == 0 ->
              {:cont, {:ok, files, total}}

            true ->
              case entry(bytes, offset, compressed, size, name) do
                {:ok, data} -> {:cont, {:ok, Map.put(files, name, data), total + size}}
                error -> {:halt, error}
              end
          end

        _, _ ->
          {:halt, {:error, :archive}}
      end)
      |> case do
        {:ok, files, _} -> {:ok, files}
        error -> error
      end
    else
      _ -> {:error, :archive}
    end
  rescue
    _ -> {:error, :archive}
  end

  def open(_), do: {:error, :size}

  defp safe_name?(name) do
    parts = name |> String.trim_trailing("/") |> String.split("/")

    byte_size(name) <= 512 and !String.contains?(name, ["\\", ":", <<0>>]) and
      Enum.all?(parts, &(&1 not in ["", ".", ".."]))
  end

  defp entry(bytes, offset, compressed, size, name) do
    with <<_::binary-size(^offset), "PK", 3, 4, _version::16, flags::little-16, method::little-16,
           _time::32, checksum::little-32, _sizes::64, name_length::little-16,
           extra_length::little-16, ^name::binary-size(name_length), _::binary-size(extra_length),
           payload::binary-size(^compressed), descriptor::binary>> <- bytes,
         true <- Bitwise.band(flags, 1) == 0,
         {:ok, data} <- expand(method, payload, size),
         true <- valid_checksum?(flags, checksum, descriptor, data, compressed, size) do
      {:ok, data}
    else
      _ -> {:error, :archive}
    end
  end

  defp valid_checksum?(flags, checksum, descriptor, data, compressed, size) do
    actual = :erlang.crc32(data)

    if Bitwise.band(flags, 8) == 0 do
      actual == checksum
    else
      case descriptor do
        <<"PK", 7, 8, ^actual::little-32, ^compressed::little-32, ^size::little-32, _::binary>> ->
          true

        <<^actual::little-32, ^compressed::little-32, ^size::little-32, _::binary>> ->
          true

        _ ->
          false
      end
    end
  end

  defp expand(0, data, size) when byte_size(data) == size, do: {:ok, data}

  defp expand(8, data, size) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, -15)
      inflate(z, data, size, [])
    after
      :zlib.close(z)
    end
  end

  defp expand(_, _, _), do: {:error, :archive}

  defp inflate(z, input, remaining, chunks) do
    {status, output} = :zlib.safeInflate(z, input)
    left = remaining - IO.iodata_length(output)

    case {status, left} do
      {:finished, 0} ->
        :ok = :zlib.inflateEnd(z)
        {:ok, IO.iodata_to_binary(Enum.reverse([output | chunks]))}

      {:continue, left} when left >= 0 ->
        inflate(z, <<>>, left, [output | chunks])

      _ ->
        {:error, :archive}
    end
  end
end
