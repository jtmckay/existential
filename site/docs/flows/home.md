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
on the web and picked by your chat model. Every Saturday, next week's dinners, Sunday to Saturday, are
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
recipe list that opens into a box: type what you feel like and the recipe is found, as above. It
asks once for `AUTOMATION_API_SECRET` (in `services/automation/.env`), which can start any
automation, and Tampermonkey asks once to let it reach `automation.<domain>`. It matches `mealie.<domain>`; for Mealie
at another address, add it to `DASHY_MEALIE_URLS` ([Dashy](../services/dashy.md#userscripts)) or the
script's *User includes* in Tampermonkey, and the first tap asks for `https://automation.<domain>`. The API is reachable only where it is (at home,
or over your VPN), wherever Mealie is. Mealie adds
up an ingredient across recipes, and leaves off what you mark *On Hand*, only once the recipe's
ingredients are parsed: *Edit → Parse* on each recipe, Mealie's own parser. What you add to the
Groceries list yourself stays there and comes along.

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
