---
name: meal_plan
x-exist-project: automation
needs:
  - mealie
  - model
machine:
  description: Plan next week's dinners from your Mealie recipes, put them on Mealie's meal plan, and send the plan.
  data:
    # The first day planned, YYYY-MM-DD; empty means next Sunday.
    MEAL_PLAN_START: {type: string, default: ""}
    # Days looked at, from the first day: 7 is Sunday to Saturday.
    MEAL_PLAN_DAYS: {type: int, default: 7}
    # The days of those that get a dinner, as `date +%a` names them.
    MEAL_PLAN_WEEKDAYS: {type: string, default: "Sun Tue Thu"}
  state_files:
    taste.md: Yours. What a week of dinners should look like; plan reads it every run.
  initial: plan
  states:
    plan:
      # A failed call (no lease, no answer) is taken again after 5, 15 and 30 minutes; a run
      # again fills only the days still open.
      invoke: {script: {name: plan, attempts: ["0", "5m", "15m", "30m"]}}
      transitions: {done: done}
      emits: [notify]
    done: {final: true}
    failed: {final: true}
x-exist-endpoints:
  # Next week, Sunday to Saturday; or <days> days from <start> (YYYY-MM-DD). Only MEAL_PLAN_WEEKDAYS get a dinner.
  - path: /meal-plan
    mcp: true
    body: none
    message:
      machine: meal_plan
  - path: /meal-plan/{start}/{days}
    mcp: true
    body: none
    patterns: {start: "\\d{4}-\\d{2}-\\d{2}", days: "1|2|3|4|5|6|7|8|9|10|11|12|13|14"}
    message:
      machine: meal_plan
      params: {MEAL_PLAN_START: "{{start}}", MEAL_PLAN_DAYS: "{{days}}"}
scripts:
  plan.sh: |
    #!/usr/bin/env bash
    # meal_plan's plan: the chat model picks a dinner for each of MEAL_PLAN_WEEKDAYS
    # from next Sunday (or MEAL_PLAN_START),
    # from every recipe in Mealie, by store/meal_plan/taste.md and the last three
    # weeks' dinners. Each goes on Mealie's meal plan; a day that already has a
    # dinner is left alone, so a run again fills only what is open.
    set -euo pipefail
    source ".decree/lib/mealie.sh"
    source ".decree/lib/model.sh"
    model_backoff   # a retried attempt waits first
    mealie_ready
    model_ready || { echo "plan: no model yet (EXIST_MODEL_URL in .env.shared)" >&2; exit 1; }
    export MODEL_TIMEOUT=600   # every recipe goes to the model, on a card it may have to load onto first

    start="$(date -d "${DECREE_DATA_MEAL_PLAN_START:-next sunday}" +%F)"
    end="$(date -d "${start} +$((DECREE_DATA_MEAL_PLAN_DAYS - 1)) day" +%F)"
    dinners() {  # dinners <from> <to>: each planned dinner, "<date> <name>"
        mealie GET "/households/mealplans?start_date=$1&end_date=$2&perPage=-1" |
            jq -r '.items[] | select(.entryType == "dinner") | "\(.date) \(.recipe.name // .title)"'
    }
    taken="$(dinners "$start" "$end" | cut -d' ' -f1)"
    open=""
    for ((i = 0; i < DECREE_DATA_MEAL_PLAN_DAYS; i++)); do
        d="$(date -d "${start} +${i} day" +%F)"
        case " ${DECREE_DATA_MEAL_PLAN_WEEKDAYS} " in *" $(date -d "$d" +%a) "*) ;; *) continue ;; esac
        grep -qxF "$d" <<<"$taken" || open+="${d}"$'\n'
    done
    [ -n "$open" ] || { echo "plan: every dinner from ${start} to ${end} is planned already"; exit 0; }

    recipes="$(mealie GET '/recipes?perPage=-1' |
        jq -c '.items[] | {slug, name, id, tags: [.tags[]?.name], time: .totalTime, about: ((.description // "")[:150])}')"
    [ -n "$recipes" ] || { echo "plan: Mealie has no recipes yet (recipe_find adds one)" >&2; exit 1; }

    reply="$(model_chat "You plan dinners. Pick one recipe for each date, from the list only, following what the household wants:

    $(cat "${DECREE_STATE_DIR}/taste.md")

    Reply with one line per date and nothing else: the date, a space, the recipe's slug." \
        "Dates:
    ${open}
    Dinners of the last three weeks:
    $(dinners "$(date -d "${start} -21 day" +%F)" "$(date -d "${start} -1 day" +%F)")

    Recipes, one JSON object per line:
    ${recipes}")"

    plan=""
    while read -r d slug _; do
        grep -qxF "$d" <<<"$open" || continue
        recipe="$(jq -c --arg s "$slug" 'select(.slug == $s)' <<<"$recipes")"
        [ -n "$recipe" ] || { echo "plan: ${d}: ${slug} is not a recipe in Mealie, skipped"; continue; }
        mealie POST /households/mealplans \
            "$(jq -nc --arg d "$d" --argjson r "$recipe" '{date: $d, entryType: "dinner", recipeId: $r.id}')" >/dev/null
        open="$(grep -vxF "$d" <<<"$open" || true)"
        plan+="$(date -d "$d" +%a) $(jq -r .name <<<"$recipe")"$'\n'
    done < <(sed 's/^[-*[:space:]]*//; s/`//g' <<<"$reply")
    [ -n "$plan" ] || { echo "plan: the model's reply named no recipe from the list" >&2; exit 1; }

    printf '%s' "$plan"
    printf '%s' "$plan" | decree emit --machine notify --param ntfy_topic=meals \
        --param ntfy_title="Dinners from $(date -d "$start" '+%b %-d')" \
        --param ntfy_click="${MEALIE_BASE_URL%/}/household/mealplan/planner/view" --param ntfy_tags=fork_and_knife >/dev/null
state:
  taste.md: |
    # What a week of dinners looks like

    Edit this. It is the whole judgment: the model reads it every week and picks
    from your Mealie recipes by it.

    Weeknights are quick, 45 minutes at most; something slower is fine on the
    weekend. No recipe twice in one week, and nothing we had in the last two weeks
    unless the list is short. Vary it: not two pasta nights or two soups in a row.
cron:
  meal_plan.md: |
    ---
    cron: "0 9 * * SAT"
    machine: meal_plan
    ---

    Next week's dinners, Sunday, Tuesday and Thursday (`MEAL_PLAN_WEEKDAYS`), picked by the chat model from your Mealie
    recipes against `workspace/.decree/store/meal_plan/taste.md`, put on Mealie's meal
    plan, and sent to the `meals` topic. A day you planned yourself is left alone.

    `./existential.sh plugin on meal_plan` turns it on. To plan now:

      docker exec automation decree emit --machine meal_plan </dev/null
---
# meal_plan

Plan next week's dinners from your Mealie recipes, put them on Mealie's meal plan, and send the plan.
