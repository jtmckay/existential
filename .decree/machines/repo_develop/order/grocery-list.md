---
machine: repo_develop
---
# The week's groceries, walked on your phone at Target

## Overview

The meal plan says what is for dinner; the groceries for it should take one tap to start and no
typing. The stack makes the list, and a person shops it: Target's bot protection (PerimeterX)
stops a scripted browser at the first product page, even one signed in, so nothing here drives a
browser, and nothing ever reaches checkout.

## Outcome

- `grocery_list` (automation, needs `mealie`) puts every recipe on Mealie's meal plan for the next
  `GROCERY_LIST_DAYS` (7) days, once per time planned, on Mealie's own *Groceries* shopping list.
  Mealie adds up and leaves off what it can (parsed ingredients, *On Hand* foods); a run takes off
  only what the last run put there, so what a person added stays. No model call.
- Items are sorted into aisles by `store/grocery_list/aisles.yml`, the person's: the aisles in
  shopping order (meat, bread and grains, produce, dairy, sauces and cans, seasonings, then Other),
  each with words; the longest word an item contains decides. The message lists them by aisle.
- It sends the list's unchecked items to the `meals` topic, the click a Target search link for the
  first item carrying the whole list after `#exist-list=`, items separated by `|`.
- `site/static/grocery-list.user.js`, served at `https://existential.company/grocery-list.user.js`,
  is a userscript (Tampermonkey, Userscripts on iPhone) on `www.target.com`: it reads the list from
  the link, and each time the cart's count goes up opens the next item's search (the item without
  what is in brackets); a bar along the bottom (black, white, the site's blue) shows the item, its
  aisle and its recipes, and skips one; its menu collapses it, hides it until a reload, or finishes
  the list. Only the tab the link opened walks it: elsewhere a toast offers to continue.
  Items go `<item>~<aisle>~<recipe numbers>`, the recipes in
  `&exist-recipes=`. `@grant none`, no requests of its own.
- `site/static/mealie-grocery-list.user.js` puts a *Send grocery list* button on Mealie's meal
  planner, and on its recipe list a magnifying glass that opens into a box whose text goes to
  `/recipe-find` (a tap elsewhere closes and clears it); both POST to `automation.<domain>` with
  `AUTOMATION_API_SECRET`, asked once and kept in Tampermonkey. On a recipe page (not its edit
  page), *New image* turns the recipe's `new image` tag on or off, through Mealie's own API as the
  person signed in.
- `recipe_image` (automation, needs `mealie`, `agent`, `comfy`), hourly, gives each recipe tagged
  `new image`, and each with no image, a new one: Claude (`agent`) finds a photo on the web, never
  one in `store/recipe_image/rejected.tsv` (a tagged recipe's image from `sources.tsv` goes there
  first); without Claude, or when it finds none, it emits a `comfy` run (`image-text`, 1024x768),
  kept in `pending.tsv` and put in by the first run that finds it done (one not done in a day is
  asked again). The tag comes off once the image is in; one `decree` notice lists what went in.
  Guide: *Dinner → A picture on every recipe*.
- The message starts with the meals, one line a day (`Wed Lemon Chicken`), then the list by aisle.
- Endpoints `/grocery-list` and `/grocery-list/{start}/{days}`; Guide: *Dinner → Shopping for it
  at Target*.

## Constraints

- No browser service, no Playwright, no CDP against a store: a person adds every item.
- The userscript stays short enough to read on its install screen.

## Acceptance Criteria

- **Given** `./existential.sh test decree`
  **Then** `grocery_list` checks alone with only `mealie`
- **Given** a meal plan with recipes
  **When** `grocery_list` runs
  **Then** Mealie's Groceries list holds their ingredients and one `meals` message links to Target
