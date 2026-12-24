defmodule SquareWeb.MaintenanceUploads do
  @moduledoc false
  import Phoenix.LiveView
  import Square.I18n, only: [t_mark: 1]

  def prepare(socket, kinds) do
    Enum.reduce(kinds, socket, fn kind, acc ->
      allow_upload(acc, kind,
        accept: ~w(.jpg .jpeg .png .webp),
        max_entries: 1,
        max_file_size: 8_000_000
      )
    end)
  end

  def remove(socket, ref) do
    case Enum.find(socket.assigns.uploads, fn
           {_, %Phoenix.LiveView.UploadConfig{entries: entries}} ->
             Enum.any?(entries, &(&1.ref == ref))

           _ ->
             false
         end) do
      {name, _} -> cancel_upload(socket, name, ref)
      nil -> socket
    end
  end

  def submit(socket, kinds, save) do
    if Enum.all?(kinds, &ready?(socket, &1)) do
      files =
        Enum.reduce(kinds, %{}, fn kind, acc ->
          case consume_uploaded_entries(socket, kind, fn %{path: path}, entry ->
                 {:postpone, {path, entry.client_type}}
               end) do
            [] -> acc
            [file] -> Map.put(acc, kind, file)
          end
        end)

      case save.(files) do
        {:ok, repair} ->
          for kind <- Map.keys(files),
              do: consume_uploaded_entries(socket, kind, fn _file, _entry -> {:ok, :stored} end)

          {:ok, repair}

        error ->
          error
      end
    else
      {:error, t_mark("Wait for uploads to finish or remove invalid photos.")}
    end
  end

  defp ready?(socket, kind) do
    upload = Map.fetch!(socket.assigns.uploads, kind)
    upload.errors == [] and Enum.all?(upload.entries, &(&1.valid? and &1.done?))
  end
end
