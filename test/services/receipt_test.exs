defmodule Square.ReceiptTest do
  use Square.DataCase
  alias Square.{Appointments, CRM, Discovery, Demo, Viewings}

  test "the same guest adds one viewing without repeating any contact information" do
    s = Demo.reset!()

    {:ok, e} =
      CRM.intake(s.agency_id, 403, %{
        "name" => "June Cheah",
        "email" => "june-cheah@example.invalid"
      })

    visitor = Discovery.visitor(s.agency_id, :crypto.strong_rand_bytes(32))
    other = Discovery.visitor(s.agency_id, :crypto.strong_rand_bytes(32))
    token = Appointments.receipt(visitor, e)
    source = {:receipt, 403, token, visitor}

    assert {:error, :unavailable} =
             Appointments.options({:receipt, 403, token, other}, ~D[2027-05-05])

    assert {:error, :unavailable} =
             Appointments.options({:receipt, 404, token, visitor}, ~D[2027-05-05])

    assert {:ok, %{choices: [first, second | _]}} = Appointments.options(source, ~D[2027-05-05])
    total = length(CRM.enquiries(s))
    assert {:ok, _} = Appointments.add_to_enquiry(source, first, Appointments.new_token())

    assert {:error, :unavailable} =
             Appointments.add_to_enquiry(source, second, Appointments.new_token())

    assert [%{contact_id: id}] = Viewings.for_enquiry(s, e.id)
    assert id == e.contact_id
    assert length(CRM.enquiries(s)) == total
  end
end
