defmodule Still.Read.Document do
  @moduledoc false

  alias Still.Read.Epub

  @elements ~w(html head body title div section article header footer main aside nav h1 h2 h3 h4 h5 h6 p span br hr pre blockquote em strong b i u s small sup sub cite q abbr code kbd samp var mark ruby rt rp bdi bdo ol ul li dl dt dd table thead tbody tfoot tr th td caption colgroup col figure figcaption a img link style)
  @void ~w(br hr img link col)
  @attributes ~w(id class style title lang dir role width height align colspan rowspan start type value alt scope name)
  @discard ~w(script iframe frame frameset object embed applet template noscript audio video source meta base)

  def render(bytes, file, asset_path) do
    # EPUB XHTML allows an empty title. In HTML, <title/> would consume the
    # rest of the document as title text, including a cover image.
    document =
      bytes
      |> String.replace(~r/<title\s*\/>/i, "<title></title>")
      |> LazyHTML.from_document()
      |> LazyHTML.to_tree()

    ["<!doctype html>", render_nodes(document, file, asset_path)]
  end

  defp render_nodes(nodes, file, asset_path),
    do: Enum.map(nodes, &render_node(&1, file, asset_path))

  defp render_node(text, _, _) when is_binary(text), do: escape(text)

  defp render_node({tag, _, _}, _, _) when tag in @discard, do: []

  defp render_node({"style", _, children}, _, _) do
    css =
      children
      |> Enum.filter(&is_binary/1)
      |> Enum.join()
      |> String.replace(~r/<\/style/i, "\\3c /style")

    ["<style>", css, "</style>"]
  end

  defp render_node({"link", attrs, _}, file, asset_path) do
    attrs = Map.new(attrs)

    case {String.downcase(attrs["rel"] || ""), asset(file, attrs["href"], asset_path)} do
      {"stylesheet", url} when is_binary(url) ->
        ["<link rel=\"stylesheet\" href=\"", escape(url), "\">"]

      _ ->
        []
    end
  end

  defp render_node({tag, attrs, children}, file, asset_path) when tag in @elements do
    safe = for {name, value} <- attrs, name in @attributes, do: attribute(name, value)

    extra =
      case tag do
        "img" ->
          case asset(file, List.keyfind(attrs, "src", 0, {"src", nil}) |> elem(1), asset_path) do
            nil -> []
            url -> attribute("src", url)
          end

        "a" ->
          case Epub.resolve(file, List.keyfind(attrs, "href", 0, {"href", nil}) |> elem(1)) do
            {path, fragment} ->
              [
                attribute("href", "#"),
                attribute("data-book-file", path),
                attribute("data-book-fragment", fragment || "")
              ]

            _ ->
              []
          end

        _ ->
          []
      end

    opening = ["<", tag, safe, extra, ">"]

    cond do
      tag in @void ->
        opening

      tag == "head" ->
        [
          opening,
          "<meta charset=utf-8><base href=\"",
          escape(asset_path.(file)),
          "\">",
          render_nodes(children, file, asset_path),
          "</head>"
        ]

      tag == "pre" ->
        # HTML parsing drops the first newline immediately after a pre tag.
        [opening, "\n", render_nodes(children, file, asset_path), "</pre>"]

      true ->
        [opening, render_nodes(children, file, asset_path), "</", tag, ">"]
    end
  end

  defp render_node({_, _, children}, file, asset_path),
    do: render_nodes(children, file, asset_path)

  defp render_node(_, _, _), do: []

  defp attribute(name, value), do: [" ", name, "=\"", escape(value), "\""]

  defp asset(file, value, asset_path) do
    case Epub.resolve(file, value) do
      {path, nil} -> asset_path.(path)
      _ -> nil
    end
  end

  defp escape(text), do: Plug.HTML.html_escape(text)
end
