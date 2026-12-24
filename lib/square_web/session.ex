defmodule SquareWeb.Session do
  import Phoenix.Component
  import Phoenix.LiveView
  alias Square.{Accounts, Scope}

  def on_mount(_, _, session, socket) do
    s = Accounts.scope(session)

    cond do
      !s ->
        {:halt, redirect(socket, to: "/login")}

      socket.view in [
        SquareWeb.TeamLive,
        SquareWeb.TransferLive,
        SquareWeb.CoverageLive,
        SquareWeb.AgencyLive
      ] and not Scope.manager?(s) ->
        {:halt, redirect(socket, to: "/today")}

      socket.assigns.live_action == :operations and (Scope.enabled?() or not Scope.manager?(s)) ->
        {:halt, redirect(socket, to: "/today")}

      socket.view == SquareWeb.DemoLive and socket.assigns.live_action == :index and
          not Scope.enabled?() ->
        {:halt, redirect(socket, to: "/today")}

      true ->
        if connected?(socket),
          do: Phoenix.PubSub.subscribe(Square.PubSub, "agency:#{s.agency_id}")

        guard = fn _, _, socket -> validate(session, socket) end

        {:cont,
         socket
         |> assign(:current_scope, s)
         |> attach_hook(:authorize, :handle_event, guard)
         |> attach_hook(:authorize, :handle_params, fn _, url, socket ->
           with {:cont, socket} <- validate(session, socket) do
             if connected?(socket), do: Square.Recent.visit(s, url)
             {:cont, socket}
           end
         end)
         |> attach_hook(:updates, :handle_info, fn
           :changed, socket ->
             with {:cont, socket} <- validate(session, socket) do
               if function_exported?(socket.view, :refresh, 1),
                 do: {:halt, socket.view.refresh(socket)},
                 else: {:halt, socket}
             end

           _, socket ->
             {:cont, socket}
         end)}
    end
  end

  defp validate(session, socket) do
    if Accounts.scope(session) == socket.assigns.current_scope do
      {:cont, socket}
    else
      {:halt, redirect(socket, to: "/login")}
    end
  end
end
