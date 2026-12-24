defmodule Square.BrandTest do
  use Square.DataCase, async: true
  alias Square.{Accounts, Activity, Brand, Clock, Demo, Scope}

  setup do
    s = Demo.base!()
    Repo.insert_all("agencies", [%{id: 45, name: "Other", clock: Clock.now(s)}])
    Repo.insert_all("actors", [%{id: 46, agency_id: 45, name: "Other", role: "manager"}])
    %{s: s, other: Scope.fetch(45, 46)}
  end

  test "allows public identity fields only, rejects invalid and duplicate domains", %{
    s: s,
    other: other
  } do
    assert Brand.public(1) == %{name: "Straits Realty", tagline: nil, logo: nil, phone: nil}

    assert {:ok, _} =
             Brand.update_site(s, %{
               "name" => "New agency",
               "tagline" => "Local homes",
               "public_phone" => "+60 000 000 111",
               "custom_domain" => "https://HOMES.EXAMPLE.INVALID/",
               "demo" => false,
               "logo_key" => "forged"
             })

    assert Brand.details(s).profile.custom_domain == "homes.example.invalid"
    assert Accounts.agency_name() == "New agency"

    assert Brand.public(1) == %{
             name: "New agency",
             tagline: "Local homes",
             logo: nil,
             phone: "+60 000 000 111"
           }

    assert {:error, cs} = Brand.update_site(other, %{"custom_domain" => "homes.example.invalid"})
    assert errors_on(cs).custom_domain

    for bad <- [
          "example.invalid/path",
          "127.0.0.1",
          "-invalid.example",
          "http://a@b.test",
          "localhost",
          "a.b:444"
        ] do
      assert {:error, cs} = Brand.update_site(s, %{"custom_domain" => bad})
      assert errors_on(cs).custom_domain
    end

    assert {:ok, _} = Brand.update_site(s, %{"custom_domain" => "", "tagline" => ""})
    refute Brand.details(s).profile.custom_domain
    refute Brand.public(1).tagline
    refute Brand.public(45)
  end

  test "public REN is opt-in and never leaks a sign-in email, inactive staff or another agency",
       %{s: s, other: other} do
    assert is_nil(Brand.agent(1, 2))
    assert {:error, _} = Brand.save_agent(s, 46, %{"ren" => "12345"})
    assert {:ok, _} = Brand.save_agent(other, 46, %{"ren" => "12345"})
    assert is_nil(Brand.agent(45, 46))

    assert {:ok, _} =
             Brand.save_agent(s, "2", %{
               "ren" => "ren-12345",
               "role" => "manager",
               "name" => "changed"
             })

    assert Brand.agent(1, 2) == %{name: "Amir Tan", ren: "REN 12345", phone: nil}
    assert {:error, cs} = Brand.save_agent(s, 3, %{"ren" => "12345"})
    assert errors_on(cs).ren
    assert {:ok, _} = Brand.save_agent(s, 2, :hide)
    assert is_nil(Brand.agent(1, 2))
    assert {:ok, _} = Brand.save_agent(s, 3, %{"ren" => "12345"})
    Repo.update_all(from(a in "actors", where: a.id == 3), set: [status: "disabled"])
    assert is_nil(Brand.agent(1, 3))
    assert {:error, _} = Brand.save_agent(s, 3, %{"ren" => "12345"})
  end

  test "all changes reject agents and revoked managers", %{s: s} do
    Repo.update_all(from(a in "actors", where: a.id == 1), set: [role: "agent"])

    for denied <- [nil, s, Scope.demo(2)] do
      assert is_nil(Brand.details(denied))
      assert {:error, :forbidden} = Brand.update_site(denied, %{"name" => "Changed"})
      assert {:error, :forbidden} = Brand.save_agent(denied, 2, %{"ren" => "20000"})
      assert {:error, :forbidden} = Brand.start_trial(denied)
      assert {:error, :forbidden} = Brand.start_subscription(denied, "77")
      assert {:error, :forbidden} = Brand.cancel_subscription(denied)
      assert {:error, :forbidden} = Brand.run(denied)
      assert {:error, :forbidden} = Brand.record_payment(denied, 1, %{})
      assert {:error, :forbidden} = Brand.undo_payment(denied, 1, "First", "Entered twice")
    end
  end

  test "correction requires a reason and a current payment, and preserves its history", %{
    s: s,
    other: other
  } do
    assert {:ok, 1} = Brand.start_subscription(s, "25")
    [i] = Brand.details(s).invoices
    payment = %{"paid_on" => "2027-05-04", "reference" => "First"}
    assert {:ok, _} = Brand.record_payment(s, i.id, payment)
    assert {:error, _} = Brand.undo_payment(other, i.id, "First", "Wrong invoice")
    assert {:error, _} = Brand.undo_payment(s, i.id, "First", "  ")
    assert {:ok, _} = Brand.undo_payment(s, i.id, "First", "Wrong invoice")
    assert [%{paid_on: nil, reference: nil}] = Brand.details(s).invoices

    assert [%{action: "Reopened subscription invoice", detail: detail} | _] =
             Activity.list(s, "subscription", i.id)

    assert detail =~ "First · Wrong invoice"
    assert {:ok, _} = Brand.record_payment(s, i.id, %{payment | "reference" => "Second"})
    assert {:error, _} = Brand.undo_payment(s, i.id, "First", "Wrong invoice")
    assert [%{reference: "Second"}] = Brand.details(s).invoices
  end

  test "trial is optional and never converts unless the manager starts tracking", %{s: s} do
    assert {:ok, _} = Brand.start_trial(s)
    assert Brand.details(s).subscription.trial_until == ~D[2027-05-17]
    assert {:error, _} = Brand.start_trial(s)
    assert {:ok, _} = Demo.advance(s, 21)
    assert {:ok, 0} = Brand.run(s)
    assert [] == Brand.details(s).invoices
    assert {:ok, 1} = Brand.start_subscription(s, "49.99")
    assert [%{amount: 4999, starts_on: ~D[2027-05-25]}] = Brand.details(s).invoices
  end

  test "honours the trial and preserves past invoice terms when stopping and restarting", %{s: s} do
    {:ok, _} = Brand.start_trial(s)
    assert {:ok, 0} = Brand.start_subscription(s, "100")
    assert {:ok, _} = Demo.advance(s, 13)
    assert {:ok, 0} = Brand.run(s)
    assert {:ok, _} = Demo.advance(s, 1)
    assert {:ok, 1} = Brand.run(s)
    assert {:ok, _} = Brand.cancel_subscription(s)
    assert {:ok, 0} = Brand.start_subscription(s, "200")
    assert {:ok, _} = Brand.update_site(s, %{"name" => "New name"})
    assert {:ok, _} = Demo.advance(s, 31)
    assert {:ok, 1} = Brand.run(s)

    assert [%{amount: 20000, bill_to: "New name"}, %{amount: 10000, bill_to: "Straits Realty"}] =
             Brand.details(s).invoices

    assert {:ok, _} = Brand.cancel_subscription(s)
    assert {:ok, _} = Demo.advance(s, 90)
    assert {:ok, 0} = Brand.run(s)
  end

  test "handles short months, repeated runs, wrong agencies and duplicate payment references", %{
    s: s,
    other: other
  } do
    {:ok, _} = Demo.advance(s, 27)
    assert {:error, _} = Brand.start_subscription(s, "0")
    assert {:error, _} = Brand.start_subscription(s, "0.012")
    assert {:ok, 1} = Brand.start_subscription(s, "120")
    assert {:error, _} = Brand.start_subscription(s, "120")
    assert {:ok, _} = Demo.advance(s, 61)
    assert {:ok, 2} = Brand.run(s)
    assert {:ok, 0} = Brand.run(s)
    [last, middle, first] = Brand.details(s).invoices
    assert first.starts_on == ~D[2027-05-31]
    assert first.ends_on == ~D[2027-06-29]
    assert middle.starts_on == ~D[2027-06-30]
    assert last.starts_on == ~D[2027-07-31]
    params = %{"paid_on" => "2027-07-31", "reference" => "Receipt 31"}
    assert {:error, _} = Brand.record_payment(other, last.id, params)
    assert {:error, _} = Brand.record_payment(s, last.id, %{params | "paid_on" => "2027-08-01"})
    assert {:ok, _} = Brand.record_payment(s, last.id, params)
    assert {:error, _} = Brand.record_payment(s, last.id, params)
    assert {:error, cs} = Brand.record_payment(s, first.id, params)
    assert errors_on(cs).reference

    assert [%{paid_on: ~D[2027-07-31]}, %{paid_on: nil}, %{paid_on: nil}] =
             Brand.details(s).invoices

    assert [%{action: "Recorded subscription payment"} | _] =
             Activity.list(s, "subscription", last.id)
  end
end
