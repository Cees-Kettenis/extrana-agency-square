defmodule Square.Brand.Logo do
  @moduledoc false
  import Square.I18n, only: [t: 1]

  @png <<137, "PNG\r\n", 26, 10>>

  # The input path comes from a completed Phoenix upload, never a request parameter.
  # Force the decoder and discard metadata before the logo becomes public.
  def read(path) do
    with {:ok, %{size: size}} when size in 1..2_000_000 <- File.stat(path),
         {:ok, binary} <- File.read(path),
         decoder when is_binary(decoder) <- decoder(binary),
         executable when is_binary(executable) <- System.find_executable("magick"),
         {<<@png, _::binary>> = output, 0} when byte_size(output) <= 524_288 <-
           System.cmd(
             executable,
             [
               "-limit",
               "time",
               "5",
               "-limit",
               "width",
               "4096",
               "-limit",
               "height",
               "4096",
               "-limit",
               "memory",
               "80MiB",
               "-limit",
               "map",
               "0",
               "-limit",
               "disk",
               "0",
               "-quiet",
               decoder <> ":" <> path <> "[0]",
               "-auto-orient",
               "-thumbnail",
               "320x200>",
               "-strip",
               "PNG32:-"
             ],
             stderr_to_stdout: true
           ) do
      {:ok, output}
    else
      nil -> {:error, t("Logo processing needs ImageMagick on the server.")}
      _ -> {:error, t("Choose a PNG or JPEG logo up to 2 MB and 4096 pixels on each side.")}
    end
  end

  defp decoder(<<@png, _::binary>>), do: "PNG"
  defp decoder(<<255, 216, 255, _::binary>>), do: "JPEG"
  defp decoder(_), do: :invalid
end
