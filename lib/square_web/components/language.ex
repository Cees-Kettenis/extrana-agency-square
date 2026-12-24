defmodule SquareWeb.Language do
  use SquareWeb, :html

  def picker(assigns) do
    assigns = assign(assigns, :language, locale())

    ~H"""
    <div id="language-picker">
      <span aria-hidden="true">{%{"en" => "EN", "ms" => "BM", "zh" => "中文"}[@language]}</span>
      <.input
        type="select"
        id="language"
        name="language"
        value={@language}
        title={t("Language")}
        aria-label={t("Language")}
        options={[{"English", "en"}, {"Bahasa Melayu", "ms"}, {"简体中文", "zh"}]}
      />
    </div>
    """
  end
end
