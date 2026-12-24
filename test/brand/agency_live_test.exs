defmodule SquareWeb.AgencyLiveTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Brand, Demo}

  setup do
    %{s: Demo.reset!()}
  end

  test "website editor updates public brand, validates host and resets with fixtures", %{
    conn: conn
  } do
    {:ok, page, _} = live(conn, "/agency")
    assert has_element?(page, "#agency-site")

    page
    |> form("#agency-site", site: %{name: "Sea View", custom_domain: "x.invalid/a"})
    |> render_submit()

    assert has_element?(page, "#agency-site .text-error")
    assert Brand.public(1).name == "Straits Realty"

    page
    |> form("#agency-site",
      site: %{
        name: "Sea View",
        public_phone: "+60 000 000 111",
        tagline: "Penang homes",
        custom_domain: "homes.example.invalid"
      }
    )
    |> render_submit()

    assert has_element?(page, "#agency-site .brand-sample h2", "Sea View")
    assert has_element?(page, "#agency-site .brand-sample p", "Penang homes")
    assert Brand.public(1).phone == "+60 000 000 111"
    Demo.reset!()
    assert Brand.public(1).name == "Straits Realty"
  end

  test "non-managers cannot access the page", %{conn: conn} do
    agent = Plug.Test.init_test_session(conn, %{"actor_id" => 2})
    assert {:error, {:redirect, %{to: "/today"}}} = live(agent, "/agency?tab=subscription")
    assert {:error, {:redirect, %{to: "/login"}}} = live(build_conn(), "/agency")
  end

  test "open public listings and brochures follow published contact details", %{s: s} do
    {:ok, listing, _} = live(build_conn(), "/homes/401")
    {:ok, brochure, _} = live(build_conn(), "/brochure/401")
    refute has_element?(listing, "#public-enquiry", "REN 11223")
    {:ok, _} = Brand.update_site(s, %{"name" => "Sea View"})
    {:ok, _} = Brand.save_agent(s, 2, %{"ren" => "11223", "public_phone" => "+60 000 000 111"})
    assert has_element?(listing, "header", "Sea View")
    assert has_element?(brochure, "#brochure header", "Sea View")
    assert has_element?(listing, "#public-enquiry", "REN 11223")
    assert has_element?(brochure, "#brochure footer", "REN 11223")
    {:ok, _} = Brand.save_agent(s, 2, :hide)
    refute has_element?(listing, "#public-enquiry", "REN 11223")
    refute has_element?(brochure, "#brochure footer", "REN 11223")
  end

  @tag :tmp_dir
  test "invalid images are rejected without publishing the other fields", %{tmp_dir: dir, s: s} do
    path = Path.join(dir, "test.png")
    File.write!(path, "not a PNG")
    assert {:error, _} = Brand.update_site(s, %{"tagline" => "Unpublished"}, path)
    assert %{logo: nil, tagline: nil} = Brand.public(1)
  end

  if System.find_executable("magick") do
    test "logo uploads are decoded, bounded and removed from public access", %{conn: conn} do
      {:ok, page, _} = live(conn, "/agency")
      img = File.read!("priv/static/images/homes/fern.jpg")

      page
      |> file_input("#agency-site", :logo, [%{name: "logo.jpg", content: img, type: "image/jpeg"}])
      |> render_upload("logo.jpg")

      page |> form("#agency-site", site: %{name: "x"}) |> render_submit()
      assert has_element?(page, "#agency-site .text-error")
      page |> form("#agency-site", site: %{name: "Logo agency"}) |> render_submit()
      assert has_element?(page, "#remove-logo")
      path = Brand.public(1).logo
      image = get(build_conn(), path)
      assert get_resp_header(image, "content-type") == ["image/png"]
      assert <<137, "PNG", _::binary>> = response(image, 200)
      assert byte_size(image.resp_body) <= 524_288
      page |> element("#remove-logo") |> render_click()
      refute Brand.public(1).logo
      assert response(get(build_conn(), path), 404) == ""
    end
  end

  test "manager adds and removes public REN details", %{conn: conn} do
    {:ok, page, _} = live(conn, "/agency")
    page |> element("a[href='/agency?tab=agents']") |> render_click()
    page |> element("#staff-2") |> render_click()

    page
    |> form("#agent-profile", agent: %{ren: "12345", public_phone: "+60 000 000 111"})
    |> render_submit()

    assert has_element?(page, "#staff-2", "REN 12345")
    assert %{name: "Amir Tan", ren: "REN 12345", phone: "+60 000 000 111"} = Brand.agent(1, 2)
    page |> element("#staff-2") |> render_click()
    page |> element("#hide-agent") |> render_click()
    assert has_element?(page, "#staff-2", "Add REN")
    refute Brand.agent(1, 2)
  end

  test "manager starts monthly invoices, records a manual payment and stops renewal", %{
    conn: conn,
    s: s
  } do
    {:ok, page, _} = live(conn, "/agency?tab=subscription")
    page |> form("#subscription-fee", subscription: %{fee: "63.70"}) |> render_submit()
    [invoice] = Brand.details(s).invoices
    assert has_element?(page, "#subscription-invoices", "RM63.70")
    page |> element("#invoices-#{invoice.id}") |> render_click()
    assert has_element?(page, "#print-invoice")
    page |> form("#invoice-payment", payment: %{reference: "Paid 123"}) |> render_submit()
    refute has_element?(page, "#invoice-payment")
    assert has_element?(page, "#subscription-invoice", "Paid 123")

    page
    |> form("#payment-correction", correction: %{reason: "Wrong reference"})
    |> render_submit()

    assert has_element?(page, "#invoice-payment")
    page |> form("#invoice-payment", payment: %{reference: "Paid 456"}) |> render_submit()
    assert has_element?(page, "#subscription-invoice", "Paid 456")
    page |> element("a[href='/agency?tab=subscription']", "All invoices") |> render_click()
    page |> element("#stop-renewal") |> render_click()
    refute has_element?(page, "#stop-renewal")
    assert has_element?(page, "#subscription-invoices", "Paid")
    assert is_nil(Brand.details(s).subscription.next_on)
  end
end
