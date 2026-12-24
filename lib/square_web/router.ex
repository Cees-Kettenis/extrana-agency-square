defmodule SquareWeb.Router do
  use SquareWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :remember_locale
    plug SquareWeb.DiscoverySession
    plug :fetch_live_flash
    plug :put_root_layout, html: {SquareWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers, %{"referrer-policy" => "no-referrer"}
    plug :private_response
  end

  defp remember_locale(conn, opts), do: SquareWeb.Locale.session(conn, opts)

  defp private_response(conn, _) do
    case conn.path_info do
      [] ->
        conn

      [section | _] when section in ~w(homes brochure visit brand) ->
        conn

      _ ->
        conn
        |> Plug.Conn.put_resp_header("cache-control", "private, no-store")
        |> Plug.Conn.put_resp_header("x-robots-tag", "noindex, nofollow")
    end
  end

  pipeline :downloads do
    plug :fetch_session
    plug :put_secure_browser_headers, %{"referrer-policy" => "no-referrer"}
    plug :private_response
  end

  scope "/", SquareWeb do
    get "/healthz", HealthController, :show
    get "/sw.js", InstallController, :worker
    get "/manifest.webmanifest", InstallController, :manifest
  end

  scope "/", SquareWeb do
    pipe_through :downloads
    get "/brand/logo/:id", BrandController, :logo
    get "/calendar.ics", AppointmentsController, :export
    get "/calendar-feed/:token", AppointmentsController, :feed
    get "/export/:kind", ToolsController, :export
    get "/repair-files/:id/:kind", MaintenanceController, :show
    get "/passport-files/:id", PassportController, :show
    get "/portal/:token/statement.csv", PortalsController, :statement
    get "/photos/:id", PhotoController, :show
  end

  scope "/", SquareWeb do
    pipe_through :browser

    live "/", PublicLive, :index
    live "/homes/:id", PublicLive, :show
    live "/compare", PublicLive, :compare
    live "/saved", PublicLive, :saved
    live "/brochure/:id", BrochureLive, :show
    live "/visit/:id", VisitLive, :new

    live_session :collection do
      live "/c/:token", CollectionLive, :show
    end

    live_session :appointment do
      live "/appointments/:token", VisitLive, :show
    end

    live_session :portal do
      live "/portal/:token", PortalLive, :show
    end

    live "/login", LoginLive, :login
    live "/activate", LoginLive, :activate
    post "/login", RoleController, :sign_in
    post "/activate", RoleController, :activate
    post "/logout", RoleController, :logout
    post "/password", RoleController, :password
    get "/setup", RoleController, :setup
    post "/setup", RoleController, :register

    if Application.compile_env(:square, :fixture_routes, false) do
      post "/role", RoleController, :switch
    end

    live_session :staff, on_mount: [SquareWeb.Session] do
      live "/account", AccountLive, :index
      live "/access/:id", PortalAccessLive, :show
      live "/planner", PlannerLive, :index
      live "/maintenance", MaintenanceLive, :index
      live "/maintenance/:id", MaintenanceLive, :show
      live "/properties", PassportLive, :index
      live "/properties/:id", PassportLive, :show
      live "/commissions", CommissionLive, :index
      live "/inbox", InboxLive, :index
      live "/transfer", TransferLive, :index
      live "/coverage", CoverageLive, :index
      live "/assistant", AssistantLive, :index
      live "/agency", AgencyLive, :index
      live "/team", TeamLive, :index
      live "/today", TodayLive, :index
      live "/operations", OperationsLive, :operations

      if Application.compile_env(:square, :fixture_routes, false) do
        live "/demo", DemoLive, :index
      end

      live "/activity", ActivityLive, :index
      live "/statements/:id", StatementLive, :show
      live "/search", SearchLive, :index
      live "/convert/:id", ConversionLive, :show
      live "/listings", ListingLive, :index
      live "/listings/new", ListingLive, :new
      live "/listings/:id", ListingLive, :show
      live "/listings/:id/edit", ListingLive, :edit
      live "/listings/:id/preview", ListingLive, :preview
      live "/contacts", ContactLive, :index
      live "/contacts/:id", ContactLive, :show
      live "/enquiries", EnquiryLive, :index
      live "/enquiries/:id", EnquiryLive, :show
      live "/owners", OwnerLive, :index
      live "/rentals", RentalLive, :index
      live "/rentals/:id", RentalLive, :show
      live "/calendar", CalendarLive, :index
      live "/calendar/new", CalendarLive, :new
      live "/calendar/:id", CalendarLive, :show
      live "/messages", MessageLive, :index
      live "/messages/:id", MessageLive, :show
    end
  end
end
