defmodule Square.Stock.LocationIndex do
  @moduledoc """
  Read-only OpenStreetMap names shared by all editors. Keep the coordinates
  packed until a user enters a matching name, including its regional variants.
  """
  def load! do
    data =
      :square
      |> Application.app_dir("priv/static/maps/malaysia.tsv.gz")
      |> File.read!()
      |> :zlib.gunzip()

    index =
      data
      |> :binary.split("\n", [:global, :trim_all])
      |> Enum.drop(1)
      |> Enum.reduce(%{}, fn row, acc ->
        [kind, label, cells] = :binary.split(row, "\t", [:global])
        record = {:binary.copy(kind), :binary.copy(label), :binary.copy(cells)}
        Map.update(acc, key(label), [record], &[record | &1])
      end)

    :persistent_term.put(__MODULE__, index)
  end

  def key(value) do
    value |> String.trim() |> String.downcase() |> String.replace(~r/\s+/u, " ")
  end

  def lookup(key) do
    for {kind, label, cells} <- Map.get(:persistent_term.get(__MODULE__), key, []) do
      points =
        for cell <- :binary.split(cells, " ", [:global]) do
          [state, lat, lon] = :binary.split(cell, ",", [:global])
          {String.to_integer(state), String.to_integer(lat), String.to_integer(lon)}
        end

      %{kind: kind, name: label, points: points}
    end
  end
end
