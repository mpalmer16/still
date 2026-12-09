defmodule Still.Read.Epub do
  @moduledoc false

  alias Still.Read.Archive

  @documents ~w(application/xhtml+xml text/html)
  @images ~w(image/jpeg image/png image/gif image/webp image/avif)
  @assets @images ++
            ~w(text/css font/woff font/woff2 font/ttf font/otf application/font-woff application/vnd.ms-opentype application/x-font-ttf)

  def parse(bytes) do
    with {:ok, files} <- Archive.open(bytes),
         "application/epub+zip" <- files["mimetype"],
         false <- Map.has_key?(files, "META-INF/encryption.xml"),
         {:ok, container} <- xml(files["META-INF/container.xml"]),
         {_, root, _} <- Enum.find(descendants(container), &match?({"rootfile", _, _}, &1)),
         package_path when is_binary(package_path) <- root["full-path"],
         {:ok, package} <- xml(files[package_path]),
         {:ok, book, resources} <- package(package, package_path, files) do
      {:ok, book, resources}
    else
      true -> {:error, :encrypted}
      {:error, _} = error -> error
      _ -> {:error, :epub}
    end
  end

  defp package(tree, path, files) do
    nodes = descendants(tree)

    manifest =
      for {"item", attrs, _} <- nodes,
          {file, nil} <- [resolve(path, attrs["href"])],
          is_binary(files[file]),
          into: %{},
          do: {attrs["id"], {file, attrs["media-type"], attrs["properties"] || ""}}

    spine =
      for {"itemref", attrs, _} <- nodes,
          attrs["linear"] != "no",
          {file, type, _} <- [manifest[attrs["idref"]]],
          type in @documents,
          do: file

    resources =
      for {file, type, _} <- Map.values(manifest), type in (@assets ++ @documents), into: %{} do
        data = files[file]
        {file, {type, data}}
      end

    toc = navigation(nodes, manifest, files, spine)

    cover_id =
      Enum.find_value(nodes, fn
        {"meta", %{"name" => "cover", "content" => id}, _} -> id
        _ -> nil
      end)

    cover =
      Enum.find_value(manifest, fn {id, {file, type, properties}} ->
        if type in @images and (id == cover_id or "cover-image" in String.split(properties)),
          do: file
      end)

    if spine != [] and
         Enum.all?(resources, fn {_, {type, data}} ->
           type not in (@documents ++ ["text/css"]) or String.valid?(data)
         end) do
      {:ok,
       %{
         "title" => metadata(nodes, "title") || "Untitled book",
         "author" => metadata(nodes, "creator"),
         "cover" => cover,
         "spine" => Enum.uniq(spine),
         "toc" => toc
       }, resources}
    else
      {:error, :epub}
    end
  end

  defp navigation(nodes, manifest, files, spine) do
    nav =
      Enum.find_value(manifest, fn {_, {file, _, properties}} ->
        if "nav" in String.split(properties), do: file
      end)

    ncx =
      Enum.find_value(nodes, fn
        {"spine", %{"toc" => id}, _} -> manifest[id]
        _ -> nil
      end)

    entries =
      case {nav, ncx} do
        {file, _} when is_binary(file) ->
          case xml(files[file]) do
            {:ok, tree} ->
              for {"nav", attrs, children} <- descendants(tree),
                  "toc" in String.split(attrs["type"] || ""),
                  {"a", %{"href" => href}, label} <- descendants(children),
                  do: {file, href, words(label)}

            _ ->
              []
          end

        {nil, {file, _, _}} ->
          case xml(files[file]) do
            {:ok, tree} ->
              for {"navPoint", _, children} <- descendants(tree),
                  {"content", %{"src" => src}, _} <- children,
                  {"navLabel", _, label} <- children,
                  do: {file, src, words(label)}

            _ ->
              []
          end

        _ ->
          []
      end

    toc =
      for {base, href, label} <- entries,
          {file, fragment} <- [resolve(base, href)],
          file in spine,
          String.trim(label) != "",
          do: %{"file" => file, "fragment" => fragment, "label" => String.trim(label)}

    if toc == [] do
      for {file, index} <- Enum.with_index(spine, 1),
          do: %{"file" => file, "fragment" => nil, "label" => "Section #{index}"}
    else
      toc
    end
  end

  defp metadata(nodes, key) do
    Enum.find_value(nodes, fn
      {^key, _, children} ->
        case String.trim(words(children)) do
          "" -> nil
          text -> String.slice(text, 0, 500)
        end

      _ ->
        nil
    end)
  end

  def resolve(base, href) when is_binary(href) do
    uri = URI.parse(href)
    path = URI.decode(uri.path || "")

    cond do
      uri.scheme || uri.host || uri.query ->
        nil

      String.contains?(path, ["\\", ":", <<0>>]) ->
        nil

      String.starts_with?(path, "/") ->
        nil

      path == "" ->
        {base, decode_fragment(uri.fragment)}

      true ->
        case Enum.reduce_while(String.split(Path.dirname(base) <> "/" <> path, "/"), [], fn
               "..", [] -> {:halt, nil}
               "..", [_ | rest] -> {:cont, rest}
               part, acc when part in ["", "."] -> {:cont, acc}
               part, acc -> {:cont, [part | acc]}
             end) do
          nil -> nil
          parts -> {parts |> Enum.reverse() |> Enum.join("/"), decode_fragment(uri.fragment)}
        end
    end
  rescue
    ArgumentError -> nil
  end

  def resolve(_, _), do: nil

  defp decode_fragment(nil), do: nil
  defp decode_fragment(fragment), do: URI.decode(fragment)

  defp xml(data) when is_binary(data) and byte_size(data) <= 2 * 1024 * 1024 do
    data =
      Regex.replace(
        ~r/<!DOCTYPE\s+[\w:-]+(?:\s+(?:PUBLIC|SYSTEM)\s+["'][^"'<>]*["'](?:\s+["'][^"'<>]*["'])?)?\s*>/,
        data,
        ""
      )

    if String.valid?(data) and !String.contains?(data, ["<!DOCTYPE", "<!ENTITY"]) do
      case :xmerl_sax_parser.stream(String.trim(data),
             event_fun: &xml_event/3,
             event_state: [{"", %{}, []}]
           ) do
        {:ok, [{_, _, children}], <<>>} -> {:ok, Enum.reverse(children)}
        _ -> {:error, :epub}
      end
    else
      {:error, :epub}
    end
  end

  defp xml(_), do: {:error, :epub}

  defp xml_event({:startElement, _, name, _, attrs}, _, stack) when length(stack) < 128 do
    attrs = Map.new(attrs, fn {_, _, key, value} -> {to_string(key), to_string(value)} end)
    [{to_string(name), attrs, []} | stack]
  end

  defp xml_event({:startElement, _, _, _, _}, _, _stack), do: throw(:xml_depth)

  defp xml_event({:endElement, _, _, _}, _, [
         {tag, attrs, children},
         {parent, props, siblings} | rest
       ]),
       do: [{parent, props, [{tag, attrs, Enum.reverse(children)} | siblings]} | rest]

  defp xml_event({:characters, text}, _, [{tag, attrs, children} | rest]),
    do: [{tag, attrs, [to_string(text) | children]} | rest]

  defp xml_event(_, _, stack), do: stack

  defp descendants(nodes) do
    Enum.flat_map(nodes, fn
      {_, _, children} = node -> [node | descendants(children)]
      _ -> []
    end)
  end

  defp words(nodes),
    do:
      Enum.map_join(nodes, fn
        {_, _, children} -> words(children)
        text -> text
      end)
end
