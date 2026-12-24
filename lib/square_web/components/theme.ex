defmodule SquareWeb.Theme do
  use SquareWeb, :html

  def picker(assigns) do
    ~H"""
    <div class="preferences">
      <SquareWeb.Language.picker />
      <div id="theme-picker" phx-update="ignore">
        <.icon name="hero-computer-desktop" class="theme-icon" />
        <.icon name="hero-sun" class="theme-icon" />
        <.icon name="hero-moon" class="theme-icon" />
        <.input
          type="select"
          id="theme"
          name="theme"
          value="system"
          aria-label={t("Colour theme")}
          title={t("Colour theme")}
          options={[{t("System"), "system"}, {t("Light"), "light"}, {t("Dark"), "dark"}]}
        />
      </div>
    </div>
    """
  end
end
