# Ten-minute walkthrough

Start the isolated [fixture test server](verification.md). These records and controls exist only in that test build. These links assume port 4000. Choose Nadia Lim on [Staff sign in](http://localhost:4000/login). Open [Today](http://localhost:4000/today) and the [public portfolio](http://localhost:4000/) separately. In [Demo controls](http://localhost:4000/demo), switch to Nadia Lim if necessary. As manager, choose Reset demo and confirm. The clock should read 4 May 2027 in Kuala Lumpur. Use fictional details only. WhatsApp messages, responses and the clock are simulated. Receipts update a local ledger and move no money.

## 0:00 to 1:30 | From the website to Today

1. Show the RM1,800 overdue and the unanswered enquiry from Farah Lee. Keep Today open.
2. On the public site choose George Town and open the [Garden room at Fern House](http://localhost:4000/homes/403). Show the photos and RM950 per month. Point out that the visitor cannot see the owner's contact details or instructions for collecting keys.
3. Submit the form as Jo Kit with `jo.kit@example.invalid`, `+60000000099`, a budget of RM950, George Town and 1 June 2027. Ask for a morning viewing.
4. Return to Today. Open unanswered enquiries and select Jo. The new record already links the room, contact and assigned agent. Farah remains a separate applicant.

## 1:30 to 3:00 | Hand over the conversation

Reassign Jo to Mei Wong. Set the stage to Contacted. Add the note "Prefers a morning visit" and set the next action to "Meet in the lobby" on 5 May. Save, then switch to Mei in Demo controls. Open Jo through search and show the note, action and assignment history. Ask the customer where a covering agent would usually find that information.

## 3:00 to 4:30 | Book and change a viewing

From Jo's enquiry, book 6 May 2027 at 10:00 for 60 minutes. Set availability from 09:00 to 13:00 and meet in the lobby. Choose Propose viewing, then Confirm viewing. Show the scheduled simulated confirmation and reminder. Open the appointment on the [calendar](http://localhost:4000/calendar) and show the same customer on the contact record.

From the enquiry, try another appointment for the same customer at the same time. Show the alternative times without saving a second booking. Return to the original, move it to 7 May at 11:00 and confirm again. Point out the cancelled reminder under Simulated WhatsApp on the appointment. For the demo, record the outcome immediately with "Garden room fits the budget". Leave the follow-up date blank to advance to negotiation.

## 4:30 to 5:30 | Win the rental

Close Jo's enquiry as Won with the reason "Terms agreed". Choose Review tenancy. Verify Jo, Daniel Lau and the Garden room. Check the prefilled term of 1 June 2027 to 31 May 2028, RM950 monthly rent and billing day 1. Enter RM1,900 as the separate deposit. Activate once. Show the one future rent charge and separate deposit.

Return to Nadia. Reopen the public portfolio. Fern House as a whole and the Garden room have gone. The Courtyard room remains available. Show Farah's follow-up to offer another property. May arrears still total RM1,800.

## 5:30 to 7:45 | Decide when to intervene

1. Open overdue rent from Today and choose [Pinang Court](http://localhost:4000/rentals/601). Kelvin Ong owes RM1,800 for 1 May. Record a bank transfer of RM700 dated 4 May, reference `MAY-A`. Show RM1,100 on the ledger and Today.
2. In Demo controls inspect the next notice, then choose Process due work. The simulated notice uses RM1,100. Choose +7 days to reach 11 May and run twice. Show the single human review and paused automatic reminders. Under Escalations on Today, use the three-dot menu to reassign the review to Mei.
3. As Nadia, record RM1,100 on 11 May with reference `MAY-B`. Advance seven more days and run again. May is settled, the review has closed and there is no new chase for that charge.

## 7:45 to 9:30 | Respect a late change of mind

In [Messages](http://localhost:4000/messages), choose All owners, the Owner introduction template and no follow-up. Preview all three people. Sofia Tan and Daniel Lau are eligible. Suraya Ng has no marketing permission. Approve the schedule. Before running it, open [Permissions](http://localhost:4000/messages?tab=permissions). Enter "Phone call" as Daniel's decision source and withdraw his marketing permission.

Return to Demo controls and run the next step without moving the clock. Open the [marketing outbox](http://localhost:4000/messages?tab=outbox&filter=marketing). Only Sofia has a simulated send. Point out Daniel's withdrawal and Suraya's missing permission. Open [Activity](http://localhost:4000/activity) to see the actions staff took and which notices the simulator handled.

## 9:30 to 10:00 | Check the next month and reset

Advance 14 days from 18 May to 1 June and run again. Open charges due today. The next Pinang Court period is active, Jo's June charge is due and the settled May charge has stayed closed. Confirm the demo reset. Check 4 May and RM1,800 overdue, then ask which workflow the customer would pay for.

## Recovery and optional checks

- If a repeat rehearsal suggests a duplicate contact, check the record before merging. Reset before repeating the complete walkthrough.
- To show a reply, schedule the owner introduction with a follow-up. Run the initial send, simulate a response from Sofia in the outbox and show her cancelled follow-up and new task on Today.
- To show early settlement, reset and record the whole RM1,800 before running any reminders. Advance seven days and run. Kelvin should have no review and no simulated chase.
- To show a sale, reset and open [Adrian's enquiry](http://localhost:4000/enquiries/502). Mark Won, enter an agreed value and a reason. Banyan House leaves the portfolio without a new tenancy.
- To show how a prospect becomes a listing, reset, open [Daniel Lau](http://localhost:4000/contacts/102) and save the owner stage as Listing secured. Choose Create draft listing. Daniel is already selected as the owner.
- To check the mobile experience, open the calendar on a phone-sized screen, select an appointment in the agenda, then return to Today and open the filtered queue. Check the primary action without horizontal page scrolling.

## Optional extensions after the main walkthrough

- **Find another room.** Reset and open [Farah's matches](http://localhost:4000/enquiries/501?matches=1). Lower the monthly limit to RM900 and choose Save and rank. Compare the Garden room and Courtyard room explanations. Shortlist the Courtyard room and preview the message. Its link opens a public listing. Nothing is sent.
- **Review renewal interest.** From a fresh reset, advance 272 days. Open [Pinang Court](http://localhost:4000/rentals/601#renewal) and show the 90-day flag. Advancing another 30 days twice shows the 60-day and 30-day flags. Select Interested and save the response. Propose RM1,850 for the next term. Show the unchanged current tenancy and ledger. Reset before returning to the arrears example.
- **Prepare an owner statement.** After the RM700 receipt, open [Sofia Tan](http://localhost:4000/contacts/101), choose View rent statement and select May 2027. The statement shows RM1,800 billed, RM700 received and RM1,100 outstanding. Use Print statement for the print layout. Reverse the receipt with a reason to demonstrate how corrections change the statement.

## Additional workflows to try separately

- Send a new website enquiry, then choose a viewing time on the receipt. Only the date and time are needed. Confirm from Calendar. Open the private guest link to request a change.
- From Farah’s enquiry, shortlist two rooms, preview and create a shared link. Open it in a second browser. Favourite a room and ask about parking. The agent sees the answers on the enquiry and a follow-up on Today.
- Create a tenant link from Kelvin Ong’s contact and an owner link from Sofia Tan’s. Use separate browser tabs. Report a leaking tap as Kelvin, enter a quote under Repairs and approve it as Sofia. Schedule the visit, enter the actual cost and check Sofia’s statement. Revoke the owner link and confirm it closes.
- In Team & roles, preview a CSV before importing. Check that duplicate rows are excluded and the proposed listings stay private until they have photos and are published.
