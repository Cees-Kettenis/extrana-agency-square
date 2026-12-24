# Local operator entry point. Use this when browser setup is disabled.
email = System.fetch_env!("MANAGER_EMAIL")

result =
  case System.argv() do
    [] ->
      Square.Accounts.bootstrap(%{"email" => email, "name" => System.fetch_env!("MANAGER_NAME")})

    ["--reissue"] ->
      Square.Accounts.reissue_first(email)

    _ ->
      {:error, "Only --reissue is supported."}
  end

case result do
  {:ok, invitation} ->
    IO.puts("Open /activate within 24 hours and use this private code for #{invitation.email}")
    IO.puts(invitation.code)

  {:error, %Ecto.Changeset{}} ->
    Mix.raise("Check the manager's name and email.")

  {:error, reason} ->
    Mix.raise(reason)
end
