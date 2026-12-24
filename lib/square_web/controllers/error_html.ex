defmodule SquareWeb.ErrorHTML do
  @moduledoc """
  This module is invoked by your endpoint in case of errors on HTML requests.

  See config/config.exs.
  """
  use SquareWeb, :html

  # If you want to customize your error pages,
  # uncomment the embed_templates/1 call below
  # and add pages to the error directory:
  #
  #   * lib/square_web/controllers/error_html/404.html.heex
  #   * lib/square_web/controllers/error_html/500.html.heex
  #
  # embed_templates "error_html/*"

  # The default is to render a plain text page based on
  # the template name. For example, "404.html" becomes
  # "Not Found".
  def render("404.html", _), do: t("Not Found")
  def render("500.html", _), do: t("Internal Server Error")
  def render("403.html", _), do: t("Forbidden")
  def render("400.html", _), do: t("Bad Request")
  def render("422.html", _), do: t("Unprocessable Entity")

  def render(template, _assigns) do
    Phoenix.Controller.status_message_from_template(template)
  end
end
