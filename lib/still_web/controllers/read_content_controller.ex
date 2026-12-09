defmodule StillWeb.ReadContentController do
  use StillWeb, :controller

  alias Still.Read
  alias Still.Read.Document

  def asset_path(id, file) do
    "/read-content/" <>
      id <>
      "/" <>
      (file
       |> String.split("/")
       |> Enum.map_join("/", &URI.encode(&1, fn char -> URI.char_unreserved?(char) end)))
  end

  def show(conn, %{"id" => id, "path" => path}) do
    file = Enum.join(path, "/")

    with true <- Regex.match?(~r/\A[a-f0-9]{64}\z/, id),
         {:ok, type, bytes} <- Read.resource(id, file) do
      conn =
        conn
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header("referrer-policy", "no-referrer")
        |> put_resp_header("cache-control", "private, max-age=3600")

      if type in ["application/xhtml+xml", "text/html"] do
        origin = Plug.Conn.request_url(%{conn | request_path: "", query_string: ""})
        source = origin <> "/read-content/" <> id <> "/"

        conn
        |> put_resp_header(
          "content-security-policy",
          "sandbox allow-same-origin; default-src 'none'; script-src 'none'; " <>
            "style-src 'unsafe-inline' #{source}; img-src data: #{source}; " <>
            "font-src data: #{source}; base-uri 'self'; form-action 'none'; frame-ancestors 'self'"
        )
        |> put_resp_content_type("text/html")
        |> send_resp(200, Document.render(bytes, file, &asset_path(id, &1)))
      else
        conn
        |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
        |> put_resp_content_type(type, nil)
        |> send_resp(200, bytes)
      end
    else
      _ -> send_resp(conn, 404, "Book content unavailable")
    end
  end
end
