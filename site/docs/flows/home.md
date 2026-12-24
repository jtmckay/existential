---
sidebar_position: 7
---

# Money, Photos and the House

The rest of life, on the same hardware and in the same files.

## Bank alerts become budget entries

Each charge alert your bank emails becomes an [Actual Budget](../services/actual-budget.md)
transaction, payee and amount filled in, a few minutes after you pay.

```bash
./existential.sh service on actual-budget
./existential.sh plugin on gmail_sync
docker compose up -d
```

What only you can do, once:

1. **At your bank**, turn on an email alert for every transaction, not just large ones, sent to
   your Gmail. Not every bank offers it.
2. **In Gmail**, filter those alerts into a label of their own, one label per bank
   (*Filter messages like these → Apply the label*).
3. **Connect the pieces**, in order:

   ```bash
   ./existential.sh run automation gmail-sync              # read-only Gmail access, in a browser
   ./existential.sh run actual-budget setup                # your budget and its accounts
   ./existential.sh run automation gmail-transactions-cron # this label goes to that account
   ```

   The last one offers the schedule in `workspace/ai/proposed/`; move it as it says to turn it
   on.

Chase alerts are read out of the box. Another bank needs its own small parser:
[Actual Budget](../integrations/actual-budget.md#another-bank).

## Your photos

[Immich](../services/immich.md): your photos and videos, backed up from your phone and
searchable, with your NAS photos added read-only.

```bash
./existential.sh service on immich
./existential.sh plugin on immich_setup
docker compose up -d
```

The admin account is made for you, with your `EXIST_EMAIL` and `EXIST_PASSWORD`. Sign in at
`https://immich.<domain>`; the phone app takes the same login.

## Dinner

Say what you feel like and a recipe for it lands in your [Mealie](../services/mealie.md), found
on the web and picked by your chat model. Every Saturday, next week's dinners, for Sunday, Tuesday and Thursday, are
planned from your recipes and sent to your phone.

```bash
./existential.sh service on mealie
./existential.sh plugin on recipe_find meal_plan
docker compose up -d
```

What only you can do, once: in Mealie, *your profile → API Tokens → Generate*, put the token in
`services/mealie/.env` as `MEALIE_API_TOKEN`, then `./existential.sh && docker compose up -d
automation`.

Then ask for a recipe, or plan any stretch of days by hand, on the
[Run page](../decree/api.md#the-run-page) (`https://automation.<domain>/`, linked from every dashboard).

What a week should look like is yours to write, in
`workspace/.decree/store/meal_plan/taste.md`. Both arrive on the `meals` topic.

### Shopping for it at Target

The week's planned recipes go on Mealie's *Groceries* list, and the list comes to your phone as one
link. Tap it and Target opens on the first item's search; each time you add something to the cart,
the next item's search opens. A bar along the bottom shows the item, its aisle and the recipes it is
for, with *Skip*; its ⋯ menu collapses it, hides it until you reload, or finishes the list. Target
opened any other way leaves you alone but for a few seconds' offer to continue an unfinished list. Nothing is bought for you: you pick each product and check out
yourself.

The list is in the order you shop, biggest first: meat, bread and grains, produce, dairy, sauces
and cans, seasonings. Which words put an item in which aisle, and the aisles' order, are yours, in
`workspace/.decree/store/grocery_list/aisles.yml`.

```bash
./existential.sh plugin on grocery_list
```

What only you can do, once, on your phone:

1. Android: install Firefox, and in it *Menu → Add-ons → Tampermonkey*. iPhone: the *Userscripts*
   app, turned on for Safari.
2. Open [grocery-list.user.js](https://existential.company/grocery-list.user.js) there and tap
   *Install*; with [Dashy](../services/dashy.md#userscripts) on, its *Userscripts* tile serves your own copy.
3. Have target.com links open in that browser, not the Target app (Android: *Settings → Apps →
   Target → Open by default*, off). The app can't run the script; its cart is the same, so check
   out wherever you like.

Then make the list from the [Run page](../decree/api.md#the-run-page) (`/grocery-list`), or from Mealie:
[mealie-grocery-list.user.js](https://existential.company/mealie-grocery-list.user.js), installed the same
way, puts a *Send grocery list* button on Mealie's meal planner, and a magnifying glass on its
recipe list that opens into a box: type what you feel like and the recipe is found, as above. On every recipe
with nutrition, it also draws the macro bar (below). It
asks once for `AUTOMATION_API_SECRET` (in `services/automation/.env`), which can start any
automation, and Tampermonkey asks once to let it reach `automation.<domain>`. It matches `mealie.<domain>`; for Mealie
at another address, add it to `DASHY_MEALIE_URLS` ([Dashy](../services/dashy.md#userscripts)) or the
script's *User includes* in Tampermonkey, and the first tap asks for `https://automation.<domain>`. The API is reachable only where it is (at home,
or over your VPN), wherever Mealie is. Mealie adds
up an ingredient across recipes, and leaves off what you mark *On Hand*, only once the recipe's
ingredients are parsed: *Edit → Parse* on each recipe, Mealie's own parser. What you add to the
Groceries list yourself stays there and comes along.

### Nutrition for each recipe

Each recipe's calories, protein, fat, carbohydrate, fiber, sugar, cholesterol and sodium per
serving, worked out from its parsed ingredients with USDA's food data, which is downloaded once
and kept on your server. A run changes nothing in Mealie unless you tell it to write: it writes a report to
`workspace/ai/nutrition/`, with what it could not count and why.

```bash
./existential.sh plugin on nutrition
docker exec automation decree emit --machine nutrition </dev/null
```

Each ingredient is matched to a USDA food once, by your chat model. A match it is sure of is
approved, and the report lists it so you can reverse it. Approve or correct the others in
`workspace/.decree/store/nutrition/foods.yml`, where you can also give a weight for something USDA
has no size for, such as a can. A recipe is counted only once every ingredient it gives a quantity
for is matched. The numbers are an estimate for the ingredients as listed, not a label.

When the report looks right, write it: try a few recipes first, then all. Only the recipes the
report calls ready are written, and only their nutrition (shown on the recipe from then on) and
a tag holding its macros, such as `macros fiber 4.1 protein 1.6 fat 3.3 carbs 24.3 sugar 17.9 water
89%`, which the Mealie userscript above draws as a bar where the first tag would be: grams a
serving, fiber in green, protein in blue, fat in white, the rest of the carbs in tan and sugar in
red, with a thin light blue line under it for how much of the serving is water. Each is backed up first, to the run's `backup/` folder, and the line that puts them back is in
the run's output.

```bash
docker exec automation decree emit --machine nutrition --param NUTRITION_WRITE=yes --param NUTRITION_SLUG="pancakes crepes" </dev/null
docker exec automation decree emit --machine nutrition --param NUTRITION_WRITE=yes </dev/null
```

### A picture on every recipe

Every recipe without a picture gets one, and one you don't like is replaced: on a recipe's page,
the Mealie userscript above has a *New image* button, which tags the recipe `new image` (tap
again to take it back). Every hour, Claude finds a photo of the dish on the web, never one you
turned down before. Without Claude, or when it finds none, [ComfyUI](../ai/comfyui.md) makes one,
which goes in at the next hour after it is done. You get one notice on the `decree` topic for
what went in, and the tag comes off.

```bash
./existential.sh plugin on recipe_image
```

What only you can do: sign Claude in once, in code-server's terminal (`claude`, then `/login`).
Until then, every picture is made by ComfyUI, which needs a host that offers it.

## Podcasts and audiobooks

The podcasts you follow download on their own, and every episode and book picks up where you
stopped, on your phone or in a browser at `https://audiobookshelf.<domain>`.

```bash
./existential.sh service on audiobookshelf
docker compose up -d
```

It needs [Caddy](../hosting/caddy.md) for that address. Turning it on asks for the NAS folder
your audiobooks and podcasts go in, if you have a NAS.

What only you can do, once: make a folder for audiobooks and one for podcasts there, add each
as a library in its *Settings → Libraries*, and follow your podcasts. Then install the stack's
CA and its app on your phone. More: [Audiobookshelf](../services/audiobookshelf.md).

## Your music

Your music collection, played from your phone or a browser at `https://navidrome.<domain>`,
from your own server, with no streaming service involved.

```bash
./existential.sh service on navidrome
docker compose up -d
```

It needs [Caddy](../hosting/caddy.md) for that address. Turning it on asks for the NAS folder
your music is in, if you have a NAS; new music there shows up within the hour.

What only you can do, once: put your music in that folder, then install the stack's CA and
[Tempus](https://github.com/eddyizm/tempus) on your phone and sign in to it with your login.
More: [Navidrome](../services/navidrome.md).

## Talk to the house

Ask out loud and the house answers, through your own [Home Assistant](../services/homeassistant.md):
speech in and out on your hardware, your chat model answering. No cloud assistant.

```bash
./existential.sh service on homeassistant wyoming-whisper wyoming-piper
docker compose up -d
```

What only you can do, once, at `https://homeassistant.<domain>`:

1. Create your account when Home Assistant asks.
2. *Settings → Devices & services → Add integration → Wyoming Protocol*, twice: host
   `wyoming-whisper`, port `10300`, then host `wyoming-piper`, port `10200`.
3. *Add integration → Extended OpenAI Conversation*, with your model's `/v1` address
   (`EXIST_MODEL_URL`) and key: this is what lets your chat model answer.
4. *Settings → Voice assistants*: pick the two Wyoming services for speech, Extended OpenAI
   Conversation as the conversation agent, and add your devices from Home Assistant's own
   screens. More: [Home Assistant → Voice](../services/homeassistant.md#voice).

## Office documents

Word, Excel and PowerPoint files, edited in the browser, in your Nextcloud.

```bash
./existential.sh service on nextcloud collabora
./existential.sh plugin on nextcloud_richdocuments
docker compose up -d
```

More: [Collabora](../storage/collabora.md).
