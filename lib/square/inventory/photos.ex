defmodule Square.Inventory.Photos do
  @moduledoc "Local listing images. Only server-generated names are stored in the gallery."
  import Square.I18n, only: [t: 1, t_mark: 1, ui_text: 1]
  @max_bytes 8_000_000
  @max_entries 10
  @invalid t_mark("Choose a valid JPEG, PNG or WebP photo up to 8 MB.")
  @unavailable t_mark("Could not store the photos. Check the available disk space and try again.")

  def max_entries, do: @max_entries
  def max_bytes, do: @max_bytes

  def path(agency_id, id) do
    if Regex.match?(~r/\A[0-9a-f]{32}\.(jpg|png|webp)\z/, id) do
      root =
        System.get_env("SQUARE_PHOTO_DIR") ||
          Path.join([System.user_home!(), ".local", "share", "agency-square", "photos"])

      Path.join([Path.expand(root), Integer.to_string(agency_id), id])
    end
  end

  def remove(scope, urls) do
    for "/photos/" <> id <- urls, file = path(scope.agency_id, id), do: File.rm(file)
  end

  # The LiveView supplies temporary files from Phoenix, never paths from a form field.
  # Keep temporary uploads available for retry if the listing fails validation.
  def with_uploads(scope, uploads, save) when length(uploads) <= @max_entries do
    store(scope.agency_id, uploads, [], save)
  end

  def with_uploads(_, _, _), do: {:error, t("Choose up to 10 photos.")}

  @doc "Validate an upload and remove common location metadata before private or public storage."
  def clean_upload(temp, type) do
    with {:ok, %{size: size}} when size in 1..@max_bytes <- File.stat(temp),
         {:ok, bytes} <- File.read(temp),
         {extension, clean} <- image(type, bytes) do
      optimize(temp, type, extension, clean, size)
    else
      _ -> {:error, ui_text(@invalid)}
    end
  end

  # Keep small images intact after metadata removal. Decode larger photos with
  # an explicit raster coder, one frame and bounded resources, never a shell.
  defp optimize(temp, type, extension, clean, size) do
    if size > 64_000 && System.find_executable("magick") do
      coder = if extension == "jpg", do: "jpeg", else: extension

      args =
        ~w(-limit time 10 -limit thread 2 -limit memory 160MiB -limit map 192MiB -limit disk 0 -limit width 12000 -limit height 12000) ++
          [
            "#{coder}:#{temp}[0]",
            "-auto-orient",
            "-resize",
            "2400x2400>",
            "-strip",
            "-quality",
            "84",
            "#{coder}:-"
          ]

      with {result, 0} <- System.cmd("magick", args, stderr_to_stdout: true),
           {^extension, data} <- image(type, result) do
        {:ok, extension, if(byte_size(result) < IO.iodata_length(clean), do: data, else: clean)}
      else
        _ -> {:error, t("Could not process this photo. Try a smaller JPEG, PNG or WebP.")}
      end
    else
      {:ok, extension, clean}
    end
  end

  defp store(_, [], urls, save), do: save.(Enum.reverse(urls))

  defp store(agency, [{temp, type} | rest], urls, save) do
    with {:ok, extension, clean} <- clean_upload(temp, type) do
      id = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower) <> "." <> extension
      file = path(agency, id)

      with :ok <- File.mkdir_p(Path.dirname(file)),
           :ok <- File.write(file, clean, [:exclusive]) do
        result = store(agency, rest, ["/photos/" <> id | urls], save)
        if match?({:error, _}, result), do: File.rm(file)
        result
      else
        _ -> {:error, ui_text(@unavailable)}
      end
    end
  end

  def copy_gallery(scope, urls, save), do: copy_gallery(scope, urls, [], save)
  defp copy_gallery(_, [], acc, save), do: save.(Enum.reverse(acc))

  defp copy_gallery(s, ["/photos/" <> key | rest], acc, save) do
    new = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower) <> Path.extname(key)

    with from when is_binary(from) <- path(s.agency_id, key),
         to when is_binary(to) <- path(s.agency_id, new),
         :ok <- File.cp(from, to) do
      result = copy_gallery(s, rest, ["/photos/" <> new | acc], save)
      if match?({:error, _}, result), do: File.rm(to)
      result
    else
      _ -> {:error, ui_text(@unavailable)}
    end
  end

  defp copy_gallery(s, [static | rest], acc, save),
    do: copy_gallery(s, rest, [static | acc], save)

  # Discard metadata that can disclose the address (EXIF, XMP and text comments).
  defp image("image/jpeg", <<255, 216, 255, _::binary>> = bytes) do
    <<255, 216, segments::binary>> = bytes
    if String.ends_with?(bytes, <<255, 217>>), do: jpeg(segments, [<<255, 216>>])
  end

  defp image("image/png", <<137, "PNG\r\n", 26, 10, 13::32, "IHDR", _::binary>> = bytes) do
    <<header::binary-size(8), chunks::binary>> = bytes
    png(chunks, [header])
  end

  defp image("image/webp", <<"RIFF", size::little-32, "WEBP", rest::binary>>)
       when size == byte_size(rest) + 4 do
    webp(rest, [], false)
  end

  defp image(_, _), do: nil

  defp jpeg(<<255, 218, _::binary>> = scan, acc), do: {"jpg", Enum.reverse([scan | acc])}

  defp jpeg(<<255, marker, size::16, data::binary-size(size - 2), rest::binary>>, acc) do
    part = if marker in [225, 237, 254], do: [], else: [<<255, marker, size::16>>, data]
    jpeg(rest, [part | acc])
  end

  defp jpeg(_, _), do: nil

  defp png(<<0::32, "IEND", _::32>> = last, acc), do: {"png", Enum.reverse([last | acc])}

  defp png(<<size::32, tag::binary-size(4), data::binary-size(size), crc::32, rest::binary>>, acc) do
    part = if tag in ~w(eXIf tEXt zTXt iTXt), do: [], else: [<<size::32>>, tag, data, <<crc::32>>]
    png(rest, [part | acc])
  end

  defp png(_, _), do: nil

  defp webp("", acc, true) do
    size = IO.iodata_length(acc) + 4
    {"webp", [<<"RIFF", size::little-32, "WEBP">>, Enum.reverse(acc)]}
  end

  defp webp(
         <<tag::binary-size(4), size::little-32, data::binary-size(size + rem(size, 2)),
           rest::binary>>,
         acc,
         seen
       ) do
    part =
      case {tag, data} do
        {metadata, _} when metadata in ["EXIF", "XMP "] ->
          []

        {"VP8X", <<flags, extra::binary>>} ->
          [tag, <<size::little-32, Bitwise.band(flags, 243)>>, extra]

        _ ->
          [tag, <<size::little-32>>, data]
      end

    webp(rest, [part | acc], seen or tag in ["VP8 ", "VP8L", "ANMF"])
  end

  defp webp(_, _, _), do: nil
end
