defmodule SquareWeb.LocaleTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{CRM, Demo, Portals}

  setup do
    %{manager: Demo.reset!()}
  end

  defp language(conn, locale), do: Plug.Test.put_req_cookie(conn, "square_locale", locale)

  defp open_page(conn, path, locale) do
    response = get(conn, path)
    assert get_resp_header(response, "content-language") == [locale]
    document = response |> html_response(200) |> LazyHTML.from_document()
    assert document |> LazyHTML.query("html") |> LazyHTML.attribute("lang") == [locale]

    assert document |> LazyHTML.query("#language option[selected]") |> LazyHTML.attribute("value") ==
             [locale]

    {:ok, view, _} = live(response)
    assert has_element?(view, "#language option[value='#{locale}'][selected]")
    view
  end

  test "English is the default and the fallback for unsupported cookies", %{conn: conn} do
    for browser <- [conn, language(conn, "invalid")] do
      view = open_page(browser, "/today", "en")
      assert has_element?(view, "h1", "Today")
      assert has_element?(view, "#language option[value='en']", "English")
      assert has_element?(view, "#language option[value='ms']", "Bahasa Melayu")
      assert has_element?(view, "#language option[value='zh']", "简体中文")
    end
  end

  @tag :guest
  test "a translated setup error and subsequent session renewal retain the browser's language",
       %{conn: conn} do
    browser = language(conn, "zh")
    invalid = post(browser, "/activate", %{"staff" => %{"setup_code" => "expired"}})
    assert redirected_to(invalid) == "/activate"
    setup = open_page(recycle(invalid), "/activate", "zh")
    assert has_element?(setup, "h1", "设置你的密码")
    assert has_element?(setup, "#flash-group", "代码无效或已过期。请向经理索取新的设置码。")

    signed_in = post(browser, "/role", %{"actor_id" => "1"})
    assert redirected_to(signed_in) == "/today"
    account = open_page(recycle(signed_in), "/account", "zh")
    assert has_element?(account, "h1", "我的账号")

    changed = signed_in |> recycle() |> language("ms")
    today = open_page(changed, "/today", "ms")
    assert has_element?(today, "h1", "Hari ini")
  end

  test "Malay and Chinese sessions retain their own locale across live filters and patches", %{
    conn: conn
  } do
    ms = open_page(language(conn, "ms"), "/today", "ms")
    zh = open_page(language(conn, "zh"), "/today", "zh")

    for {view, title, date, filtered_title, viewings} <- [
          {ms, "Hari ini", "Selasa, 4 Mei 2027", "Beban kerja", "Lawatan"},
          {zh, "今天", "2027年5月4日 星期二", "工作量", "看房"}
        ] do
      assert has_element?(view, "h1", title)
      assert has_element?(view, ".dashboard .page-head", date)
      assert has_element?(view, "#metric-overdue strong", "RM1,800")

      view
      |> form("#today-filters", %{date: "2027-05-05", agent_id: "3", property_id: "203"})
      |> render_change()

      assert has_element?(view, "h1", filtered_title)
      assert has_element?(view, "#today-filters input[name=date][value='2027-05-05']")
      assert has_element?(view, "#metric-viewing", viewings)
      view |> element("#metric-viewing") |> render_click()
      assert has_element?(view, ".work-list h2", viewings)
      assert has_element?(view, "#queue a[href='/calendar/801']")
      view |> element("#today-filters a[href='/today']") |> render_click()
      assert has_element?(view, "h1", title)
    end
  end

  test "a Chinese enquiry appears in an open Malay workspace with guest content intact", %{
    conn: conn,
    manager: s
  } do
    staff = language(conn, "ms")
    queue = open_page(staff, "/today?kind=unanswered", "ms")
    guest = open_page(language(build_conn(), "zh"), "/homes/403", "zh")
    assert has_element?(guest, "#public-enquiry[aria-label='房产咨询']")
    assert has_element?(guest, "#submit-enquiry", "发送咨询")

    note = ~s(今天 & Today <script id="guest-note">Today</script>)
    email = "today@example.invalid"

    guest
    |> form("#public-enquiry", enquiry: %{name: "Today", email: email, message: note})
    |> render_submit()

    assert has_element?(guest, "#enquiry-received h1", "已收到咨询")

    [record] = Enum.filter(CRM.enquiries(s), &(&1.contact.email == email))
    assert record.contact.name == "Today"
    assert record.message == note
    assert record.listing_id == 403
    assert has_element?(queue, "h1", "Hari ini")
    assert has_element?(queue, "#queue a[href='/enquiries/#{record.id}']", "Today")

    detail = open_page(staff, "/enquiries/#{record.id}", "ms")
    assert has_element?(detail, "#book-viewing", "Tempah lawatan")
    assert has_element?(detail, "h1", ~r/^Today$/)

    assert detail
           |> element("blockquote")
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.text() == note

    refute has_element?(detail, "blockquote script")
    refute has_element?(detail, "#guest-note")
  end

  @tag :guest
  test "an anonymous owner keeps Chinese statement labels on invalid, empty and populated periods",
       %{conn: conn, manager: s} do
    {:ok, token} = Portals.issue(s, 101, "owner")
    owner = open_page(language(conn, "zh"), "/portal/#{token}", "zh")
    assert has_element?(owner, ".portal-page header", "业主门户")
    assert has_element?(owner, "#portal-statement h2", "租金对账单")
    owner |> form("#portal-period", period: %{from: "2027-06", to: "2027-05"}) |> render_submit()
    assert has_element?(owner, "#portal-statement [role=alert]", "请选择有效的月份范围，起始月份应在前。")
    owner |> form("#portal-period", period: %{from: "2027-04", to: "2027-04"}) |> render_submit()
    assert has_element?(owner, "#portal-statement", "所选月份没有租金账单。")
    owner |> form("#portal-period", period: %{from: "2027-05", to: "2027-05"}) |> render_submit()
    assert has_element?(owner, "#portal-period button", "查看对账单")
    assert has_element?(owner, "#portal-bills tr", "RM1,800")
    assert has_element?(owner, "#download-statement[href*='from=2027-05']")
  end

  @tag :guest
  test "manifest shortcut names follow the browser language while URLs remain stable", %{
    conn: conn
  } do
    for {locale, names} <- [
          {"en", ["Today's work", "Calendar", "New enquiry"]},
          {"ms", ["Tugas hari ini", "Kalendar", "Pertanyaan baharu"]},
          {"zh", ["今日任务", "日历", "新建咨询"]}
        ] do
      response = conn |> language(locale) |> get("/manifest.webmanifest")
      assert get_resp_header(response, "content-language") == [locale]
      assert get_resp_header(response, "vary") == ["Cookie"]
      manifest = response |> response(200) |> Jason.decode!()
      assert manifest["lang"] == locale
      assert Enum.map(manifest["shortcuts"], & &1["name"]) == names

      assert Enum.map(manifest["shortcuts"], & &1["url"]) == [
               "/today",
               "/calendar",
               "/enquiries?new=1"
             ]
    end
  end
end
