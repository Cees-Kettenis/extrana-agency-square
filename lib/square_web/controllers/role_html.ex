defmodule SquareWeb.RoleHTML do
  use SquareWeb, :html

  def setup(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="auth-page">
        <header class="page-head">
          <a href="/" class="auth-brand"><img src="/images/mark.svg" width="32" height="32" alt="" />Agency Square</a>
          <SquareWeb.Theme.picker />
        </header>
        <div class="auth-box">
          <.form
            for={@form}
            class="stack"
            id="create-agency"
            action="/setup"
            method="post"
          >
            <h1>{t("Set up your agency")}</h1>
            <p class="muted">{t("You’ll be the first manager. You can invite your team next.")}</p>
            <p :if={@error} class="error" role="alert">{@error}</p>
            <.input
              field={@form[:agency_name]}
              label={t("Public agency name")}
              autocomplete="organization"
              minlength="2"
              maxlength="70"
              required
            />
            <.input
              field={@form[:name]}
              label={t("Your name")}
              autocomplete="name"
              minlength="2"
              maxlength="70"
              required
            />
            <.input
              field={@form[:email]}
              type="email"
              label={t("Work email")}
              autocomplete="username"
              maxlength="160"
              required
            />
            <.input
              field={@form[:password]}
              type="password"
              label={t("Password · 12 or more characters")}
              autocomplete="new-password"
              minlength="12"
              maxlength="128"
              required
            />
            <.input
              field={@form[:password_confirmation]}
              type="password"
              label={t("Confirm password")}
              autocomplete="new-password"
              maxlength="128"
              required
            />
            <button id="create-workspace" class="primary">{t("Create workspace")}</button>
          </.form>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
