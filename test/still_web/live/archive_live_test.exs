defmodule StillWeb.ArchiveLiveTest do
  use StillWeb.ConnCase
  import Phoenix.LiveViewTest

  alias Still.{Repo, Storage, Writing}
  alias Still.Writing.CollectionLock

  test "reader tags are reusable and filter Find independently of text", %{conn: conn} do
    {:ok, first} = Writing.save_entry(nil, "A quiet shore")
    {:ok, second} = Writing.save_entry(nil, "A quiet forest")
    {:ok, reader, _} = live(conn, ~p"/w/#{first.id}")
    render_submit(form(reader, ".piece-tags form", %{"tag" => "Winter sky"}))
    assert has_element?(reader, ".piece-tags button", "Winter sky")
    {:ok, other, _} = live(conn, ~p"/w/#{second.id}")
    assert has_element?(other, "#tag-choices option[value='Winter sky']")
    {:ok, view, _} = live(conn, ~p"/pages")

    render_change(
      form(view, "#search-form", %{"search" => %{"query" => "quiet", "tag" => "Winter sky"}})
    )

    assert has_element?(view, ".entry-row", "shore")
    refute has_element?(view, ".entry-row", "forest")
    assert has_element?(view, "a[href*='tag=Winter+sky']")
    render_submit(form(other, ".piece-tags form", %{"tag" => "winter SKY"}))
    assert Writing.Tags.names() == ["Winter sky"]
    render_click(element(reader, ".piece-tags button[phx-click=remove_tag]"))
    assert Writing.Tags.for_entry(first) == []
    assert Writing.Tags.for_entry(second) == ["Winter sky"]
  end

  test "opening previews skip repeated titles and retain the first two lines" do
    assert Writing.Search.opening_preview(
             "Winter\n\nWinter\n\n  A frozen lake\nAt dawn\nLast line",
             "Winter"
           ) == "  A frozen lake\nAt dawn"
  end

  test "pages can be found by a phrase and opened", %{conn: conn} do
    {:ok, matched} = Writing.save_entry(nil, "An imaginary quartet played in the cellar")
    {:ok, _} = Writing.save_entry(nil, "The garden was quiet")

    {:ok, view, html} = live(conn, ~p"/pages")
    assert html =~ "imaginary quartet"
    assert html =~ "garden"

    render_change(element(view, "#search-form"), %{"search" => %{"query" => "quartet"}})
    assert_patch(view, ~p"/pages?q=quartet")
    assert has_element?(view, ".entry-row", "imaginary quartet")
    refute render(view) =~ "garden"

    assert has_element?(
             view,
             "a[href^='/read/#{matched.id}?'][href*='q=quartet'][href$='#passage-1']"
           )
  end

  @tag :tmp_dir
  test "Set aside follows a notebook piece through saves and can mark it for Correspondence", %{
    conn: conn,
    tmp_dir: root
  } do
    {:ok, _} = Storage.set_folder(root)
    location = Storage.collection_location()

    {:ok, _} =
      Writing.create_folder_notebook(%{
        "key" => "Field book",
        "label" => "Field book",
        "relative_path" => "Field book"
      })

    File.mkdir_p!(Path.join(root, "Field book"))
    File.write!(Path.join(root, "Field book/1.txt"), "Set aside these words")
    {:ok, [piece]} = Still.Poems.list(location)

    {:ok, other} =
      Still.Poems.save(location, Still.Poems.new(location), %{body: "Leave these words here"})

    {:ok, reader, _} = live(conn, ~p"/notebooks/read/#{piece.entry_id}")
    render_click(element(reader, "#set-aside-piece"))
    assert has_element?(reader, "#set-aside-piece[aria-pressed=true]")
    refute Map.get(Still.Correspondence.writing_status(location).focused, piece.id, false)

    {:ok, saved} = Still.Poems.save(location, piece, %{body: "Set aside these revised words"})
    {:ok, aside, _} = live(conn, ~p"/pages?aside=1")
    assert has_element?(aside, ".entry-row", "Set aside these revised words")
    refute has_element?(aside, ".entry-row", other.body)
    render_click(element(aside, "button[phx-click=mark_set_aside_for_correspondence]"))
    assert Still.Correspondence.writing_status(location).focused[saved.id]
    assert has_element?(aside, ".entry-row", "Set aside these revised words")
    {:ok, returned, _} = live(conn, ~p"/notebooks/read/#{piece.entry_id}?from=find&aside=1")
    assert has_element?(returned, "a[href*='aside=1']", "Back to results")
    render_click(element(returned, "#set-aside-piece"))
    {:ok, empty, _} = live(conn, ~p"/pages?aside=1")
    refute has_element?(empty, ".entry-row")
    assert Still.Correspondence.writing_status(location).focused[saved.id]
    {:ok, wander, _} = live(conn, ~p"/w/#{piece.entry_id}")
    render_click(element(wander, "#set-aside-piece"))
    assert has_element?(wander, "#set-aside-piece[aria-pressed=true]")
  end

  test "Find shows notebook provenance for current and earlier matches, with a fallback", %{
    conn: conn
  } do
    notebook = "Early Notebooks/Lists 3"

    entry =
      %Still.Writing.Entry{}
      |> Still.Writing.Entry.changeset(%{
        origin: "before",
        title: "Synthetic notebook piece",
        body: "A cobalt lantern",
        notebook: notebook,
        source_key: Ecto.UUID.generate(),
        source: %{"artifacts" => [%{"path" => "Early Notebooks/Lists 3/14. Synthetic.doc"}]}
      })
      |> Still.Repo.insert!()

    %Still.Writing.Entry{}
    |> Still.Writing.Entry.changeset(%{
      origin: "before",
      title: "Unplaced synthetic piece",
      body: "Another cobalt lantern",
      source_key: Ecto.UUID.generate()
    })
    |> Still.Repo.insert!()

    {:ok, found, _} = live(conn, ~p"/pages?q=cobalt")

    assert has_element?(
             found,
             ".entry-row[href^='/notebooks/read/#{entry.id}?'][href*='from=find'] .entry-notebook",
             "Early/Notebook 3, No. 14"
           )

    assert has_element?(found, ".entry-date", "from before")

    {:ok, current} = Writing.save_entry(entry, "A different brass lamp", checkpoint: true)
    [version] = Writing.list_versions(current)
    {:ok, earlier, _} = live(conn, ~p"/pages?q=cobalt&earlier=1")

    assert has_element?(
             earlier,
             ".entry-row[href^='/notebooks/read/#{entry.id}?'][href*='from=find'][href*='version=#{version.id}'] .entry-notebook",
             "Early/Notebook 3, No. 14"
           )

    assert has_element?(
             earlier,
             ".entry-row[href^='/notebooks/read/#{entry.id}?'][href*='from=find'][href*='version=#{version.id}'] .earlier-label",
             "Earlier words"
           )
  end

  @tag :tmp_dir
  test "Find reports collection lock errors, then retries the same search", %{
    conn: conn,
    tmp_dir: root
  } do
    folder = Path.join(root, "writing")
    File.mkdir_p!(folder)
    File.write!(Path.join(folder, "quartet.md"), "An imaginary quartet played in the cellar.")
    assert {:ok, _} = Storage.set_folder(folder)

    parent = self()

    owner =
      spawn(fn ->
        result =
          CollectionLock.with_lock(Repo.config()[:database], fn ->
            send(parent, :collection_lock_held)

            receive do
              :release -> :released
            end
          end)

        send(parent, {:collection_lock_released, result})
      end)

    on_exit(fn -> if Process.alive?(owner), do: Process.exit(owner, :kill) end)
    assert_receive :collection_lock_held

    {:ok, view, _html} = live(conn, ~p"/pages?q=quartet")

    assert has_element?(view, "#search-collection-problem[role=alert]", "Try again")
    assert has_element?(view, "#search-collection-problem", "updating this collection")
    refute has_element?(view, ".entry-row")
    refute has_element?(view, ".archive-empty")
    refute has_element?(view, "#search-status", "No matches.")

    send(owner, :release)
    assert_receive {:collection_lock_released, :released}

    view |> element("#search-collection-problem button") |> render_click()

    assert has_element?(view, ".entry-row", "imaginary quartet")
    refute has_element?(view, "#search-collection-problem")
  end
end
