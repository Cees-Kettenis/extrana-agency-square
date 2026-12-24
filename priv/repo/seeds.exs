cond do
  Square.Scope.enabled?() ->
    Square.Scope.demo() || Square.Demo.reset!()

  Square.Accounts.unconfigured?() ->
    IO.puts("Create the first manager at /setup.")

  true ->
    IO.puts("Existing agency preserved.")
end
