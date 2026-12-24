defmodule Square.I18n do
  @moduledoc """
  The translation boundary. Use t/1,2 or tn/3,4 for text and t_mark/1 for
  labels stored in constants. Resolve marked labels at display time with
  ui_text/1. Never pass customer content or stored business values for translation.
  """
  alias SquareWeb.Gettext, as: Backend
  @locales ~w(en ms zh)

  def normalize(value) when value in @locales, do: value
  def normalize(_), do: "en"
  def locales, do: @locales
  def in_locale(value, fun), do: Gettext.with_locale(Backend, normalize(value), fun)
  def locale, do: Gettext.get_locale(Backend)
  def put_locale(value), do: Gettext.put_locale(Backend, normalize(value))

  defmacro t(key, bindings \\ []) do
    quote do
      require Gettext.Macros
      Gettext.Macros.gettext_with_backend(SquareWeb.Gettext, unquote(key), unquote(bindings))
    end
  end

  defmacro tn(one, many, n, bindings \\ []) do
    quote do
      require Gettext.Macros

      Gettext.Macros.ngettext_with_backend(
        SquareWeb.Gettext,
        unquote(one),
        unquote(many),
        unquote(n),
        unquote(bindings)
      )
    end
  end

  defmacro t_mark(key) do
    quote do
      require Gettext.Macros
      Gettext.Macros.gettext_noop_with_backend(SquareWeb.Gettext, unquote(key))
    end
  end

  def ui_text(value) when is_binary(value), do: Gettext.gettext(Backend, value)
  def ui_text(value), do: value

  def ui_variants(value) do
    Enum.uniq(for lang <- @locales, do: in_locale(lang, fn -> ui_text(value) end))
  end

  def validation({message, opts}) do
    if count = opts[:count] do
      Gettext.dngettext(Backend, "errors", message, message, count, opts)
    else
      Gettext.dgettext(Backend, "errors", message, opts)
    end
  end

  def local_date(value, format), do: Square.LocalDate.format(value, format, locale())
end
