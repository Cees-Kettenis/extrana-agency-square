defmodule SquareWeb.Gettext do
  @moduledoc "Gettext catalogues for the agency application. Use Square.I18n for all UI copy."
  use Gettext.Backend, otp_app: :square, default_locale: "en"
end
