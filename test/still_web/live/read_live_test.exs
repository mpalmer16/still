defmodule StillWeb.ReadLiveTest do
  use StillWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  alias Still.Read

  @chapter """
  <html><head><title/><link rel="stylesheet" href="style.css" />
  <meta http-equiv="refresh" content="0;url=https://example.invalid/" />
  </head><body><p class="stanza" id="poem">first<br />&#160;second</p>
  <pre>   one

     two</pre>
  <script>throw Error()</script><img src="https://example.invalid/cover.jpg" onerror="throw Error()" />
  <a href="https://example.invalid/">outside</a></body></html>
  """

  defp epub(extra \\ %{}) do
    files =
      Map.merge(
        %{
          "mimetype" => "application/epub+zip",
          "META-INF/container.xml" =>
            ~s(<container><rootfile full-path="Book/book.opf"/></container>),
          "Book/book.opf" => """
          <package xmlns:dc="http://purl.org/dc/elements/1.1/">
            <metadata><dc:title>Small Poems</dc:title><dc:creator>A Writer</dc:creator></metadata>
            <manifest>
              <item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>
              <item id="poems" href="Poems.xhtml" media-type="application/xhtml+xml"/>
              <item id="css" href="style.css" media-type="text/css"/>
              <item id="cover" href="cover.png" media-type="image/png" properties="cover-image"/>
            </manifest>
            <spine><itemref idref="poems"/></spine>
          </package>
          """,
          "Book/nav.xhtml" =>
            ~s(<html xmlns:epub="http://www.idpf.org/2007/ops"><nav epub:type="toc"><a href="Poems.xhtml#poem">First poem</a></nav></html>),
          "Book/Poems.xhtml" => @chapter,
          "Book/style.css" => ".stanza { margin-left: 3em; }",
          "Book/cover.png" => <<137, 80, 78, 71>>
        },
        extra
      )

    {:ok, {_, bytes}} =
      :zip.create(
        ~c"small.epub",
        Enum.map(files, fn {name, data} -> {String.to_charlist(name), data} end),
        [:memory]
      )

    bytes
  end

  @tag :tmp_dir
  test "PDFs share the bookshelf and resume by page through the native reader",
       %{conn: conn, tmp_dir: dir} do
    previous = Application.get_env(:still, :native_control_token)
    token = String.duplicate("p", 32)
    Application.put_env(:still, :native_control_token, token)
    on_exit(fn -> Application.put_env(:still, :native_control_token, previous) end)
    authorized = put_req_header(conn, "x-still-native-token", token)

    # The Mac importer validates pages with PDFKit before sending this metadata.
    bytes = "%PDF-1.4\nfixture bytes for storage and delivery\n%%EOF"
    path = Path.join(dir, "Collected Verse.pdf")
    File.write!(path, bytes)
    id = Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
    import_params = %{path: path, format: "pdf", page_count: 5, checksum: id}

    assert authorized |> post(~p"/native/read/import", import_params) |> json_response(200) ==
             %{"id" => id}

    assert authorized |> post(~p"/native/read/import", import_params) |> json_response(200) ==
             %{"id" => id}

    assert [%{"format" => "pdf", "title" => "Collected Verse"}] = Read.library()
    assert conn |> get(~p"/native/read/pdf/#{id}") |> json_response(403)
    assert authorized |> get(~p"/native/read/pdf/#{id}") |> response(200) == bytes

    assert authorized
           |> post(~p"/native/read/pdf/#{id}/position", %{page: 3})
           |> json_response(200) == %{"saved" => true}

    assert {:error, :position} = Read.save_position(id, %{"page" => 5})
    assert {:error, :annotation} = Read.annotate(id, %{"kind" => "bookmark", "page" => 3})

    {:ok, shelf, _} = live(conn, ~p"/read")
    assert has_element?(shelf, ".read-books a", "Collected Verse")
    assert has_element?(shelf, ".read-book-resume", "Continue reading")
    assert has_element?(shelf, ".read-current .read-book-location", "Page 4 of 5")
    {:ok, reader, _} = live(conn, ~p"/read/books/#{id}")
    assert has_element?(reader, "[phx-hook=PdfReader][data-page='3']")
    refute has_element?(reader, "[data-annotation-form]")
  end

  test "imports through the library, resumes, and keeps reader marks", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/read")

    bytes = epub()

    for _ <- 1..2 do
      upload =
        file_input(view, "#epub-import", :epub, [
          %{name: "small.epub", content: bytes, type: "application/epub+zip"}
        ])

      assert render_upload(upload, "small.epub") =~ "data-phx-done-refs"
      assert render_submit(view, "import") =~ "Small Poems"
    end

    assert [book] = Read.library()
    id = book["id"]
    assert book["cover"] == "Book/cover.png"

    assert [%{"file" => "Book/Poems.xhtml", "fragment" => "poem", "label" => "First poem"}] =
             book["toc"]

    {:ok, reader, html} = live(conn, ~p"/read/books/#{id}")
    assert html =~ "sandbox=\"allow-same-origin\""
    assert html =~ "First poem"
    assert has_element?(reader, ".read-toolbar [data-read-drawer]", "Contents")

    assert has_element?(
             reader,
             "aside.read-drawer[hidden] .read-contents button",
             "First poem"
           )

    assert has_element?(reader, ".read-toolbar details.read-note:not([open]) textarea")
    assert has_element?(reader, "[data-read-paper][aria-pressed=false]", "Light page")

    location = %{"file" => "Book/Poems.xhtml", "offset" => 35}
    render_hook(reader, "position", location)
    assert Read.position(id) == location
    assert [%{"current" => true, "location_label" => "Section 1 of 1"}] = Read.shelf()

    for kind <- ~w(bookmark favorite highlight note) do
      render_hook(
        reader,
        "annotate",
        Map.merge(location, %{
          "kind" => kind,
          "quote" => "first",
          "start" => 0,
          "note" => "Return here."
        })
      )
    end

    assert length(Read.annotations(id)) == 4
    {:ok, reopened, html} = live(conn, ~p"/read/books/#{id}")
    assert html =~ "Return here."
    assert html =~ "&quot;offset&quot;:35"

    [{mark, _} | _] = Read.annotations(id)
    render_click(reopened, "remove-mark", %{"id" => to_string(mark)})
    assert length(Read.annotations(id)) == 3
    assert {:error, :position} = Read.save_position(id, %{"file" => "../other", "offset" => 0})

    path = StillWeb.ReadContentController.asset_path(id, "Book/Poems.xhtml")
    response = get(conn, path)
    assert [policy] = get_resp_header(response, "content-security-policy")
    assert policy =~ "script-src 'none'"
    assert policy =~ "default-src 'none'"
    assert policy =~ "sandbox allow-same-origin"
    assert policy =~ "/read-content/#{id}/"

    html = html_response(response, 200)
    assert html =~ "first<br>"
    assert html =~ "\u00a0second"
    assert html =~ "   one\n\n   two"
    assert html =~ "style.css"
    refute html =~ "example.invalid"
    refute html =~ "<script"
    refute html =~ "onerror"

    assert get(conn, StillWeb.ReadContentController.asset_path(id, "Book/style.css"))
           |> response(200) == ".stanza { margin-left: 3em; }"
  end

  @tag :tmp_dir
  test "the native picker can import only through the authenticated local endpoint", %{
    conn: conn,
    tmp_dir: dir
  } do
    previous = Application.get_env(:still, :native_control_token)
    token = Ecto.UUID.generate()
    Application.put_env(:still, :native_control_token, token)
    on_exit(fn -> Application.put_env(:still, :native_control_token, previous) end)

    path = Path.join(dir, "Small Poems.epub")
    File.write!(path, epub())

    assert conn |> post(~p"/native/read/import", %{path: path}) |> json_response(403)
    assert Read.library() == []

    authorized = put_req_header(conn, "x-still-native-token", token)

    assert %{"id" => id} =
             authorized |> post(~p"/native/read/import", %{path: path}) |> json_response(200)

    assert %{"title" => "Small Poems"} = Read.get(id)

    assert %{"error" => message} =
             authorized
             |> post(~p"/native/read/import", %{path: path <> ".missing"})
             |> json_response(422)

    assert message =~ "could not find"
  end

  test "rejects traversal, encrypted files, and invalid metadata" do
    assert {:error, :archive} = Still.Read.Epub.parse(epub(%{"../outside" => "text"}))

    assert {:error, :encrypted} =
             Still.Read.Epub.parse(epub(%{"META-INF/encryption.xml" => "<encryption/>"}))

    assert {:error, :epub} =
             Still.Read.Epub.parse(
               epub(%{
                 "Book/book.opf" =>
                   "<!DOCTYPE package [<!ENTITY x SYSTEM 'file:///tmp/test'>]><package/>"
               })
             )

    assert {:error, :archive} = Still.Read.Epub.parse("not a zip")
    assert Read.library() == []
  end

  test "checks expanded lengths even if a ZIP directory advertises a smaller member" do
    {:ok, {_, bytes}} =
      :zip.create(~c"size.zip", [{~c"data.txt", String.duplicate("a", 80_000)}], [:memory])

    {offset, _} = :binary.match(bytes, <<"PK", 1, 2>>)
    size_offset = offset + 24
    <<before::binary-size(^size_offset), _::32, rest::binary>> = bytes

    assert {:error, :archive} =
             Still.Read.Archive.open(<<before::binary, 5::little-32, rest::binary>>)
  end
end
