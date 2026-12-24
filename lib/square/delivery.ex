defmodule Square.Delivery do
  @callback schedule(Square.Scope.t(), map()) :: {:ok, map()} | {:error, term()}
  @callback cancel(Square.Scope.t(), String.t(), integer(), String.t()) :: term()
  @callback run(Square.Scope.t()) :: term()
end
