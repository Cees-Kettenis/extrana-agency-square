defmodule SquareWeb.CommissionLiveTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{CRM, Commissions, Demo, Scope}

  setup do
    s = Demo.reset!()

    {:ok, _} =
      CRM.update_enquiry(s, 502, %{
        "status" => "won",
        "reason" => "Accepted",
        "agreed_value" => "500000"
      })

    %{s: s}
  end

  test "manager can review the split, record a partial payout, correct it and replace terms", %{
    s: s,
    conn: conn
  } do
    {:ok, view, _} = live(conn, "/commissions")
    assert has_element?(view, "#deals-502[href='/commissions?enquiry_id=502']")
    view |> element("#deals-502") |> render_click()
    assert has_element?(view, "#approve-commission[disabled]")

    terms = %{
      rate: "2.5",
      agent_rate: "60",
      broker: "Other agent",
      broker_rate: "50",
      referrer: "Referral partner",
      referral: "250"
    }

    view |> form("#commission-split", split: terms) |> render_change()
    assert has_element?(view, "#commission-preview", "RM12,500")
    assert has_element?(view, "#commission-preview", "RM3,600")
    refute has_element?(view, "#approve-commission[disabled]")
    view |> form("#commission-split", split: terms) |> render_submit()
    assert has_element?(view, "#commission-ledger", "RM10,100 outstanding")
    view |> element("#pay-agent") |> render_click()
    assert has_element?(view, "#payout_amount[value='3600']")

    view
    |> form("#commission-payout", payout: %{amount: "250", reference: "BANK-1"})
    |> render_submit()

    assert has_element?(view, "#allocation-agent", "RM3,350 due")
    refute has_element?(view, "#void-commission")
    assert has_element?(view, "#commission-entries", "BANK-1")
    assert %{entries: [payout]} = Commissions.get(s, 502)
    view |> element("#reverse-payment-#{payout.id}") |> render_click()
    assert has_element?(view, "#commission-correction", "RM250")
    assert has_element?(view, "#commission-correction", "BANK-1")

    view
    |> form("#commission-correction", correction: %{reason: "Wrong amount"})
    |> render_submit()

    assert has_element?(view, "#commission-entries", "Wrong amount")
    assert has_element?(view, "#allocation-agent", "RM3,600 due")
    view |> element("#void-commission") |> render_click()
    view |> form("#commission-correction", correction: %{reason: "New terms"}) |> render_submit()
    assert has_element?(view, "#commission-split")
    assert has_element?(view, "#commission-history", "New terms")
    assert has_element?(view, "#split_agent_rate[value='60']")
    assert has_element?(view, "#split_broker[value='Other agent']")
    view |> form("#commission-split", split: %{method: "fixed"}) |> render_change()
    assert has_element?(view, "#split_fixed")

    view
    |> form("#commission-split",
      split: %{
        fixed: "1250",
        agent_rate: "100",
        broker: "",
        broker_rate: "",
        referrer: "",
        referral: ""
      }
    )
    |> render_submit()

    assert has_element?(view, "#allocation-agent", "RM1,250 due")
    view |> element("#pay-agent") |> render_click()
    view |> form("#commission-payout", payout: %{reference: "BANK-2"}) |> render_submit()
    assert has_element?(view, "#commission-ledger", "Settled")
    {:ok, all, _} = live(conn, "/commissions")
    all |> element("#commission-due") |> render_click()
    refute has_element?(all, "#deals-502")
    all |> element("#commissions-settled") |> render_click()
    assert has_element?(all, "#deals-502", "RM1,250 paid")
  end

  test "an old payment form cannot pay against a replacement split", %{conn: conn, s: s} do
    terms = %{"method" => "fixed", "fixed" => "1250", "agent_rate" => "100"}
    assert {:ok, old} = Commissions.approve(s, 502, terms, {50_000_000, 3})
    {:ok, view, _} = live(conn, "/commissions?enquiry_id=502")
    view |> element("#pay-agent") |> render_click()
    assert has_element?(view, "#payout_amount[value='1250']")
    assert {:ok, _} = Commissions.void(s, old.id, "New split")
    assert {:ok, _} = Commissions.approve(s, 502, %{terms | "fixed" => "2000"}, {50_000_000, 3})

    render_submit(view, "save-payment", %{
      "payout" => %{"reference" => "OUTDATED", "amount" => "1250", "paid_on" => "2027-05-04"}
    })

    assert has_element?(view, "#allocation-agent", "RM2,000 due")
    refute has_element?(view, "#commission-payout")
    assert %{paid: 0, entries: []} = Commissions.get(s, 502)
  end

  test "a won rental links directly to conversion while waiting for agreed rent", %{
    conn: conn,
    s: s
  } do
    {:ok, _} = CRM.update_enquiry(s, 501, %{"status" => "won", "reason" => "Terms agreed"})
    {:ok, view, _} = live(conn, "/commissions?enquiry_id=501")
    assert has_element?(view, "#commission-convert[href='/convert/501']")
    refute has_element?(view, "#commission-split")
  end

  test "agents see only their own earnings and cannot write through forged events", %{
    conn: conn,
    s: s
  } do
    assert {:ok, _} =
             Commissions.approve(
               s,
               502,
               %{
                 "method" => "fixed",
                 "fixed" => "2000",
                 "agent_rate" => "50",
                 "broker" => "Third party",
                 "broker_rate" => "50"
               },
               {50_000_000, 3}
             )

    {:ok, view, _} =
      live(init_test_session(conn, %{"actor_id" => 3}), "/commissions?enquiry_id=502")

    assert has_element?(view, "#commission-ledger", "RM500 outstanding")
    refute has_element?(view, "#allocation-broker")
    refute has_element?(view, "#pay-agent")
    refute has_element?(view, "#commission-history")
    render_click(view, "pay", %{"recipient" => "agent"})
    refute has_element?(view, "#commission-payout")
    assert %{paid: 0} = Commissions.get(Scope.demo(3), 502)
    other = init_test_session(conn, %{"actor_id" => 2})

    assert {:error, {:live_redirect, %{to: "/commissions"}}} =
             live(other, "/commissions?enquiry_id=502")
  end
end
