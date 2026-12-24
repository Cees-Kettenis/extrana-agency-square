defmodule SquareWeb.MatchingComponents do
  use SquareWeb, :html
  alias Square.CRM.Matching

  attr :e, :map, required: true
  attr :form, :any, required: true
  attr :results, :any, required: true
  attr :summary, :map, required: true
  attr :preview, :boolean, required: true
  attr :collection, :map, default: nil
  attr :url, :string, default: nil

  def comparison(assigns) do
    first = assigns.e.contact.name |> String.split() |> List.first()

    text =
      if assigns.url do
        "Hi #{first}, compare the homes I picked for you and choose a viewing time here.\n\n#{assigns.url}"
      else
        assigns.summary.preview
      end

    assigns = assign(assigns, message: text)

    ~H"""
    <div class="page-head">
      <div>
        <.link class="eyebrow" patch={"/enquiries/#{@e.id}"}>{t("Return to enquiry")}</.link>
        <h1>{t("Matches for %{name}", name: @e.contact.name)}</h1>
      </div>
    </div>
    <div :if={@collection} id="shared-status" class="page-head">
      <span>{t("Shared until %{date} · Shortlist changes appear automatically.",
        date: SquareWeb.CRMComponents.time(@collection.expires_at)
      )}</span>
      <button
        id="stop-sharing"
        class="danger"
        phx-click="revoke"
        phx-value-link={@collection.id}
        data-confirm={t("Stop sharing this shortlist? The link will stop working for everyone.")}
      >{t("Stop sharing")}</button>
    </div>
    <section :if={@preview && @summary.preview} class="panel" id="share-preview">
      <div class="page-head">
        <h2>{t("Share shortlist")}</h2>
        <.link patch={"/enquiries/#{@e.id}?matches=1"}>{t("Close preview")}</.link>
      </div>
      <div :if={!@url} class="row share-choice">
        <button
          :if={!@collection}
          id="share-link"
          class="primary"
          phx-click="share"
          phx-disable-with={t("Creating…")}
        >{t("Create shared link")}</button>
        <button
          :if={@collection}
          id="replace-link"
          phx-click="share"
          phx-value-replace={@collection.id}
          data-confirm={t("Replace the current link? Everyone using it will need the new link.")}
        >{t("Replace link")}</button>
        <span class="muted">{if @collection,
          do: t("Lost the link? Replacing it disables the previous one."),
          else:
            t(
              "For 14 days, anyone with the link can compare homes, favourite them and ask questions."
            )}</span>
      </div>
      <div :if={@url} class="share-choice stack">
        <.input
          id="collection-url"
          name="link"
          label={t("Copy this link now. Only shown here once.")}
          value={@url}
          readonly
        />
        <div class="actions">
          <button
            id="copy-collection"
            class="primary"
            data-source="collection-url"
            phx-click={JS.dispatch("square:copy")}
          >{t("Copy link")}</button>
          <a id="open-collection" target="_blank" href={@url} rel="noreferrer noopener">{t(
            "Open customer view"
          )}</a>
        </div>
      </div>
      <details id="share-message" open={!!@url}>
        <summary>
          {if @url, do: t("Ready-to-copy message"), else: t("Or share individual listing links")}
        </summary>
        <.input
          type="textarea"
          id="preview-text"
          name="preview"
          label={if @url, do: t("Message with one link"), else: t("Message with separate links")}
          readonly
          value={@message}
          rows={if @url, do: "4", else: "7"}
        />
        <div class="actions">
          <button
            type="button"
            id="copy-shortlist"
            data-source="preview-text"
            phx-click={JS.dispatch("square:copy")}
          >{t("Copy message")}</button>
          <span class="muted">{t("Nothing has been sent.")}</span>
        </div>
      </details>
    </section>
    <section :if={@summary.unavailable != []} class="panel" id="unavailable-shortlist">
      <h2>{t("Shortlist changed")}</h2>
      <p>{t("These selections are no longer available and have been left out of the preview.")}</p>
      <div class="actions">
        <button
          :for={id <- @summary.unavailable}
          type="button"
          phx-click="shortlist"
          phx-value-listing={id}
          phx-value-selected="false"
        >{t("Remove listing #%{id}", id: id)}</button>
      </div>
    </section>
    <section class="panel">
      <h2>{t("Customer preferences")}</h2>
      <.form for={@form} phx-submit="rank" id="matching-preferences" class="stack">
        <div class="crm-fields">
          <.input
            field={@form[:transaction]}
            label={t("Looking to")}
            type="select"
            options={[{t("Rent"), "rent"}, {t("Buy"), "sale"}]}
          />
          <.input
            field={@form[:space]}
            label={t("Space")}
            type="select"
            options={[{t("Room"), "room"}, {t("Whole property"), "whole"}, {t("Either"), "any"}]}
          />
          <.input
            field={@form[:budget]}
            label={t("Limit (RM)")}
            type="number"
            min="0.01"
            step="0.01"
            placeholder={t("Flexible")}
          />
          <.input
            field={@form[:areas]}
            label={t("Areas, comma separated")}
            maxlength="200"
            placeholder={t("Any area")}
          />
          <.input field={@form[:move_in]} label={t("Move in by")} type="date" />
        </div>
        <div class="row">
          <button class="primary" type="submit">{t("Save and rank")}</button>
          <span class="muted">{t(
            "Use monthly rent or total purchase price. Saving updates the enquiry preferences."
          )}</span>
        </div>
      </.form>
    </section>
    <div class="page-head" id="matches-heading">
      <h2>{t("Available listings")}</h2>
      <.link
        :if={!@preview && @summary.preview}
        id="preview-shortlist"
        class="button primary"
        patch={"/enquiries/#{@e.id}?matches=1&preview=1#share-preview"}
      >{t("Share shortlist (%{count})", count: @summary.selected)}</.link>
    </div>
    <div id="match-results" class="stack" phx-update="stream">
      <div id="match-empty" class="panel empty">{t("No listings are available for comparison.")}</div>
      <article :for={{dom_id, item} <- @results} id={dom_id} class="panel crm-match">
        <div class="crm-match-header">
          <img
            :if={item.home.photos != []}
            src={List.first(item.home.photos)}
            alt=""
            width="104"
            height="72"
            loading="lazy"
          />
          <div>
            <div class="row">
              <h3><.link href={"/homes/#{item.id}"}>{item.home.title}</.link></h3>
              <span :if={item.original} class="badge">{t("Original enquiry")}</span>
            </div>
            <div :if={item.response && item.selected}>
              <p :if={item.response.reaction == "favourite"} class="badge">{t("Guest favourite")}</p>
              <p :if={item.response.reaction == "dismissed"} class="muted">
                {t("Passed over")}{if item.response.reason, do: " · " <> item.response.reason}
              </p>
              <p :if={item.response.question}>{t("Asked")} · {item.response.question}</p>
            </div>
            <p>
              {Matching.display_price(item.home)} · {t("%{score} of %{total} preferences met",
                score: item.score,
                total: item.out_of
              )}
            </p>
          </div>
          <button
            id={"shortlist-#{item.id}"}
            type="button"
            phx-click="shortlist"
            phx-value-listing={item.id}
            phx-value-selected={to_string(!item.selected)}
            aria-pressed={to_string(item.selected)}
            aria-label={
              if(item.selected,
                do: t("Remove %{title} from shortlist", title: item.home.title),
                else: t("Shortlist %{title}", title: item.home.title)
              )
            }
            class={item.selected && "primary"}
          >{if item.selected, do: t("Remove from shortlist"), else: t("Shortlist")}</button>
        </div>
        <dl class="crm-match-reasons">
          <div :for={fact <- item.facts} class={"result-#{fact.result}"}>
            <dt>{fact.label}</dt>
            <dd><strong>{outcome(fact.result)}</strong> · {fact.detail}</dd>
          </div>
        </dl>
      </article>
    </div>
    """
  end

  defp outcome(:match), do: t("Yes")
  defp outcome(:miss), do: t("No")
  defp outcome(:neutral), do: t("Flexible")
end
