defmodule Square.Accounts.Password do
  @moduledoc false
  import Square.I18n, only: [t: 1]
  # Store a version byte alongside the salt to allow future upgrades.
  def hash(password) do
    salt = :crypto.strong_rand_bytes(16)
    <<1, salt::binary, derive(password, salt)::binary>>
  end

  def valid?(password, <<1, salt::binary-size(16), hash::binary-size(32)>>)
      when is_binary(password) and byte_size(password) <= 512 do
    Plug.Crypto.secure_compare(derive(password, salt), hash)
  end

  def valid?(_, _) do
    derive("unavailable", :crypto.strong_rand_bytes(16))
    false
  end

  def validate(%{"password" => p, "password_confirmation" => confirm})
      when is_binary(p) and byte_size(p) <= 512 do
    cond do
      String.length(p) > 128 -> {:error, t("Use up to 128 characters.")}
      String.length(String.trim(p)) < 12 -> {:error, t("Use at least 12 characters.")}
      p != confirm -> {:error, t("The passwords do not match.")}
      true -> :ok
    end
  end

  def validate(_), do: {:error, t("Enter and confirm a password of 12 to 128 characters.")}

  defp derive(password, salt), do: :crypto.pbkdf2_hmac(:sha256, password, salt, 600_000, 32)
end
