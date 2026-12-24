---
name: grocery_list
x-exist-project: automation
needs:
  - mealie
machine:
  description: Put the next days of Mealie's meal plan on Mealie's Groceries list, and send that list as a Target link.
  data:
    # The first day shopped for, YYYY-MM-DD; empty means today.
    GROCERY_LIST_START: {type: string, default: ""}
    # Days of the meal plan on the list, from the first day.
    GROCERY_LIST_DAYS: {type: int, default: 7}
  state_files:
    aisles.yml: Yours. The aisles in the order you shop, each with the words that put an item in it.
  initial: list
  states:
    list:
      invoke: list
      transitions: {done: done}
      emits: [notify]
    done: {final: true}
    failed: {final: true}
x-exist-endpoints:
  # The next 7 days; or <days> days from <start> (YYYY-MM-DD).
  - path: /grocery-list
    mcp: true
    body: none
    message:
      machine: grocery_list
  - path: /grocery-list/{start}/{days}
    mcp: true
    body: none
    patterns: {start: "\\d{4}-\\d{2}-\\d{2}", days: "1|2|3|4|5|6|7|8|9|10|11|12|13|14"}
    message:
      machine: grocery_list
      params: {GROCERY_LIST_START: "{{start}}", GROCERY_LIST_DAYS: "{{days}}"}
scripts:
  list.sh: |
    #!/usr/bin/env bash
    # grocery_list's list: every recipe on Mealie's meal plan from today (or
    # GROCERY_LIST_START) for GROCERY_LIST_DAYS days goes on Mealie's "Groceries"
    # shopping list, once per time it is planned; Mealie adds up what it can (a
    # parsed ingredient, by food and unit) and leaves off what you have on hand.
    # A run first takes off what the last one put there; what you added stays.
    # The list's unchecked items go to the meals topic as a Target link that the
    # grocery-list userscript walks, one search per item.
    set -euo pipefail
    source ".decree/lib/mealie.sh"
    mealie_ready

    start="$(date -d "${DECREE_DATA_GROCERY_LIST_START:-today}" +%F)"
    end="$(date -d "${start} +$((DECREE_DATA_GROCERY_LIST_DAYS - 1)) day" +%F)"
    plan="$(mealie GET "/households/mealplans?start_date=${start}&end_date=${end}&perPage=-1" | jq -c '.items[]')"
    recipes="$(jq -s -c '[.[] | select(.recipeId) | .recipeId] | group_by(.) |
        map({recipeId: .[0], recipeIncrementQuantity: length})' <<<"$plan")"
    [ "$recipes" != "[]" ] || { echo "list: no recipe planned from ${start} to ${end}"; exit 0; }

    list="$(mealie GET '/households/shopping/lists?perPage=-1' | jq -r '.items[] | select(.name == "Groceries") | .id' | head -1)"
    [ -n "$list" ] || list="$(mealie POST /households/shopping/lists '{"name": "Groceries"}' | jq -r .id)"
    old="$(mealie GET "/households/shopping/lists/${list}" |
        jq -r '[.listItems[] | select((.recipeReferences // []) | length > 0) | "ids=\(.id)"] | join("&")')"
    [ -z "$old" ] || mealie DELETE "/households/shopping/items?${old}" >/dev/null
    mealie POST "/households/shopping/lists/${list}/recipe" "$recipes" >/dev/null

    # Each unchecked item, in aisle order (the aisle whose longest word it contains; a
    # tie goes to the aisle listed first, none is Other, last), with the recipes it is
    # for. Mealie merges the same unparsed line from several recipes without adding it
    # up, so such a line says how many times over: "1 lb ground beef (× 2)".
    aisles="$(yq -o=json '.' "${DECREE_STATE_DIR}/aisles.yml")"
    sorted="$(mealie GET "/households/shopping/lists/${list}" | jq -c --argjson aisles "$aisles" \
        --argjson plan "$(jq -s -c . <<<"$plan")" '
        ($aisles | to_entries) as $al
        | ([$plan[] | select(.recipe) | {key: .recipeId, value: .recipe.name}] | from_entries) as $name
        | ([$name[]] | unique) as $recipes
        | {recipes: $recipes, items: ([.listItems[] | select(.checked | not)
            | (if .food then "\(.food.name) (\([(.quantity // 0 | select(. > 0) | tostring), (.unit.name // empty)] | join(" ")))"
               else ([.recipeReferences[]? | .recipeScale // 1] | add // 1) as $k | (.display // .note) + (if $k > 1 then " (× \($k))" else "" end) end | gsub("[|#~&]"; " ") | sub(" \\(\\)$"; "")) as $text
            | ($text | ascii_downcase) as $lc
            | ([range($al | length) as $i | $al[$i].value[] as $w | select($lc | test("\\b" + $w))
                | {i: $i, a: $al[$i].key, n: ($w | length)}] | sort_by(-.n, .i) | first // {i: ($al | length), a: "Other"}) as $hit
            | {text: $text, i: $hit.i, aisle: $hit.a,
               r: ([.recipeReferences[]?.recipeId | $name[.] // empty] | unique | map(. as $n | $recipes | index($n)))}]
            | sort_by(.i))}')"
    [ "$(jq '.items | length' <<<"$sorted")" -gt 0 ] || { echo "list: Groceries is empty: everything planned is on hand"; exit 0; }

    first="$(jq -r '.items[0].text | sub(" *\\(.*$"; "")' <<<"$sorted")"
    link="https://www.target.com/s?searchTerm=$(jq -rn --arg q "$first" '$q | @uri')"
    link+="#exist-list=$(jq -r '[.items[] | "\(.text)~\(.aisle)~\(.r | join(","))"] | join("|") | @uri' <<<"$sorted")"
    link+="&exist-recipes=$(jq -r '.recipes | map(gsub("[|#~&]"; " ")) | join("|") | @uri' <<<"$sorted")"

    # The meals first, by day (one with no recipe says so: nothing of it is on the
    # list), then the list by aisle.
    meals="$(jq -s -r 'sort_by(.date)[] | (.date | strptime("%Y-%m-%d") | mktime | strftime("%a")) + " "
        + (.recipe.name // .title // "?") + (if .entryType != "dinner" then " (\(.entryType))" else "" end)
        + (if .recipeId then "" else " (no recipe)" end)' <<<"$plan")"
    body="MEALS"$'\n'"${meals}"$'\n\n'"$(jq -r '.items | group_by(.i) |
        map("\(.[0].aisle | ascii_upcase)\n" + (map(.text) | join("\n"))) | join("\n\n")' <<<"$sorted")"
    printf '%s\n' "$body"

    printf '%s' "$body" | decree emit --machine notify --param ntfy_topic=meals \
        --param ntfy_title="Groceries, $(date -d "$start" '+%b %-d') to $(date -d "$end" '+%b %-d')" \
        --param ntfy_click="$link" --param ntfy_tags=shopping_cart >/dev/null
state:
  aisles.yml: |
    # The order you shop in, first aisle first, each with the words that put an item
    # there. The longest word an item contains wins ("cream of mushroom" over
    # "cream"); an item with none of them is Other, last. Edit freely.
    Meat: [beef, chicken, pork, turkey, sausage, bacon, ham, steak, roast, chuck, meatball, salmon, shrimp, fish, tuna]
    Bread & grains: [bread, bun, roll, tortilla, pasta, penne, spaghetti, macaroni, noodle, rice, oats, flour, cracker]
    Produce: [onion, green onion, potato, carrot, spinach, lettuce, tomato, zucchini, eggplant, bell pepper, jalapeño, lemon, lime, garlic, ginger, celery, broccoli, mushroom, avocado, cilantro, parsley, cucumber]
    Dairy & eggs: [milk, cheese, cream, butter, egg, yogurt, sour cream, parmesan, cheddar, mozzarella]
    Sauces & cans: [can, can diced, cream of mushroom, tomato paste, sauce, soup, onion soup, paste, vinegar, syrup, honey, mustard, worcestershire, soy, ketchup, mayo, broth, stock, beans, salsa, chiles, oil, sugar]
    Seasonings: [salt, pepper, black pepper, pepper flakes, cumin, basil, oregano, paprika, cinnamon, powder, garlic powder, seasoning, thyme, rosemary, nutmeg]
---
# grocery_list

Put the next days of Mealie's meal plan on Mealie's Groceries list, and send that list as a Target
link: with the [grocery-list userscript](https://existential.company/grocery-list.user.js) on your
phone, each item you add to the cart opens the next one's search.
