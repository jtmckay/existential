---
name: nutrition
x-exist-project: automation
needs:
  - mealie
  - model
machine:
  description: Work out each Mealie recipe's nutrition per serving from its parsed ingredients and USDA data on the stack; a dry run unless told to write.
  data:
    # Recipe slugs, separated by spaces; empty means every recipe.
    NUTRITION_SLUG: {type: string, default: ""}
    # "yes" writes each ready recipe's nutrition to Mealie, backed up first; anything else is a dry run.
    NUTRITION_WRITE: {type: string, default: ""}
  state_files:
    foods.yml: Yours. Each Mealie food's USDA match; approve, correct or add a weight here.
  initial: run
  states:
    run:
      invoke: run
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
x-exist-endpoints:
  # A dry run of every recipe, or of one by its slug.
  - path: /nutrition
    mcp: true
    body: none
    message:
      machine: nutrition
  - path: /nutrition/{slug}
    mcp: true
    body: none
    patterns: {slug: "[a-z0-9-]+"}
    message:
      machine: nutrition
      params: {NUTRITION_SLUG: "{{slug}}"}
x-exist-lib:
  nutrition/restore.sh: |
    #!/usr/bin/env bash
    # restore.sh <backup dir> [slug...]: puts back each recipe's nutrition, settings and tags as
    # its backup has them (every backed-up recipe when no slug is named), and checks them.
    # A write's backups are in workspace/ai/nutrition/<run>/backup/. Run from /workspace.
    set -euo pipefail
    source ".decree/lib/mealie.sh"
    dir="$1"; shift
    if [ "$#" -eq 0 ]; then for f in "$dir"/*.json; do set -- "$@" "$(basename "$f" .json)"; done; fi
    for slug in "$@"; do
        old="$(cat "${dir}/${slug}.json")"
        mealie PATCH "/recipes/${slug}" "$(jq -c '{nutrition, settings, tags}' <<<"$old")" >/dev/null
        if [ "$(mealie GET "/recipes/${slug}" | jq -c '{nutrition, settings, tags: [.tags[]?.id]}')" = "$(jq -c '{nutrition, settings, tags: [.tags[]?.id]}' <<<"$old")" ]; then
            echo "${slug}: restored"
        else echo "${slug}: NOT restored, check it in Mealie" >&2; fi
    done
  fdc.sh: |
    #!/usr/bin/env bash
    # fdc.sh — USDA FoodData Central (SR Legacy and Foundation Foods), downloaded once
    # and kept as one SQLite file. Sourced.
    #
    #   fdc_db   prints the database's path, loading it first if it is missing
    #
    # Only what nutrition reads is kept: each food's description (with a full-text
    # index), the nutrients per 100 g that Mealie has a field for and water, and the household
    # portions with their gram weights. A new Foundation release, or a change to what is
    # kept (the version, v2: water too), is a new file name below; the old database is left
    # for a person to delete.
    #
    #   FDC_DIR   where the zips and the database live (default /data/nutrition)

    FDC_DIR="${FDC_DIR:-/data/nutrition}"
    FDC_SR="FoodData_Central_sr_legacy_food_csv_2018-04"
    FDC_FOUNDATION="FoodData_Central_foundation_food_csv_2026-10-29"

    fdc_db() {
        local db="${FDC_DIR}/fdc-${FDC_SR##*_}-${FDC_FOUNDATION##*_}-v2.sqlite"
        [ -s "$db" ] && { printf '%s\n' "$db"; return 0; }
        mkdir -p "$FDC_DIR"
        local tmp z t
        tmp="$(mktemp -d)"
        for z in "$FDC_SR" "$FDC_FOUNDATION"; do
            [ -s "${FDC_DIR}/${z}.zip" ] || curl -fsSL --max-time 600 -o "${FDC_DIR}/${z}.zip" \
                "https://fdc.nal.usda.gov/fdc-datasets/${z}.zip" || { rm -rf "$tmp"; return 1; }
            for t in food food_nutrient food_portion measure_unit; do
                sqlite3 :memory: "SELECT writefile('${tmp}/${z}.${t}.csv', data) FROM zipfile('${FDC_DIR}/${z}.zip')
                    WHERE name = '${z}/${t}.csv'" >/dev/null
            done
        done
        sqlite3 "${db}.part" <<SQL || { rm -rf "$tmp" "${db}.part"; return 1; }
    .mode csv
    CREATE TEMP TABLE f (fdc_id INT, data_type TEXT, description TEXT, food_category_id TEXT, publication_date TEXT);
    CREATE TEMP TABLE fn (id INT, fdc_id INT, nutrient_id INT, amount REAL, data_points TEXT, derivation_id TEXT, min TEXT, max TEXT, median TEXT, footnote TEXT, min_year_acquired TEXT);
    CREATE TEMP TABLE fp (id INT, fdc_id INT, seq_num INT, amount REAL, measure_unit_id INT, portion_description TEXT, modifier TEXT, gram_weight REAL, data_points TEXT, footnote TEXT, min_year_acquired TEXT);
    CREATE TEMP TABLE mu (id INT, name TEXT);
    .import --skip 1 ${tmp}/${FDC_SR}.food.csv f
    .import --skip 1 ${tmp}/${FDC_FOUNDATION}.food.csv f
    .import --skip 1 ${tmp}/${FDC_SR}.food_nutrient.csv fn
    .import --skip 1 ${tmp}/${FDC_FOUNDATION}.food_nutrient.csv fn
    .import --skip 1 ${tmp}/${FDC_SR}.food_portion.csv fp
    .import --skip 1 ${tmp}/${FDC_FOUNDATION}.food_portion.csv fp
    .import --skip 1 ${tmp}/${FDC_FOUNDATION}.measure_unit.csv mu

    CREATE TABLE food (fdc_id INTEGER PRIMARY KEY, dataset TEXT, description TEXT);
    INSERT INTO food SELECT fdc_id, CASE data_type WHEN 'foundation_food' THEN 'Foundation' ELSE 'SR Legacy' END, description
        FROM f WHERE data_type IN ('foundation_food', 'sr_legacy_food');
    CREATE VIRTUAL TABLE food_fts USING fts5(description, content='food', content_rowid='fdc_id');
    INSERT INTO food_fts(rowid, description) SELECT fdc_id, description FROM food;

    -- Per 100 g. Energy: SR Legacy's 1008; Foundation's Atwater specific (2048), else general (2047), else 1008.
    -- Sugars: 2000, else 1063.
    CREATE TABLE nutrient (fdc_id INTEGER, key TEXT, per100g REAL, PRIMARY KEY (fdc_id, key));
    INSERT OR IGNORE INTO nutrient
        SELECT fn.fdc_id, CASE fn.nutrient_id
            WHEN 1003 THEN 'protein' WHEN 1004 THEN 'fat' WHEN 1258 THEN 'saturated' WHEN 1257 THEN 'trans'
            WHEN 1292 THEN 'mono' WHEN 1293 THEN 'poly' WHEN 1005 THEN 'carbohydrate' WHEN 1079 THEN 'fiber'
            WHEN 1253 THEN 'cholesterol' WHEN 1093 THEN 'sodium' WHEN 1051 THEN 'water' END, fn.amount
        FROM fn JOIN food USING (fdc_id)
        WHERE fn.nutrient_id IN (1003, 1004, 1258, 1257, 1292, 1293, 1005, 1079, 1253, 1093, 1051);
    INSERT OR IGNORE INTO nutrient SELECT fn.fdc_id, 'calories', fn.amount FROM fn JOIN food USING (fdc_id)
        WHERE fn.nutrient_id = 2048 AND food.dataset = 'Foundation';
    INSERT OR IGNORE INTO nutrient SELECT fn.fdc_id, 'calories', fn.amount FROM fn JOIN food USING (fdc_id)
        WHERE fn.nutrient_id = 2047 AND food.dataset = 'Foundation';
    INSERT OR IGNORE INTO nutrient SELECT fn.fdc_id, 'calories', fn.amount FROM fn JOIN food USING (fdc_id)
        WHERE fn.nutrient_id = 1008;
    INSERT OR IGNORE INTO nutrient SELECT fn.fdc_id, 'sugar', fn.amount FROM fn JOIN food USING (fdc_id)
        WHERE fn.nutrient_id = 2000;
    INSERT OR IGNORE INTO nutrient SELECT fn.fdc_id, 'sugar', fn.amount FROM fn JOIN food USING (fdc_id)
        WHERE fn.nutrient_id = 1063;

    -- One household measure: "1 cup" is amount 1, unit "cup"; SR Legacy's unit is mostly
    -- "undetermined", its modifier then names the measure ("cup", "large", "clove").
    CREATE TABLE portion (fdc_id INTEGER, amount REAL, unit TEXT, modifier TEXT, description TEXT, grams REAL);
    INSERT INTO portion SELECT fp.fdc_id, CASE WHEN fp.amount > 0 THEN fp.amount ELSE 1 END,
            CASE WHEN mu.name IS NULL OR mu.name = 'undetermined' THEN '' ELSE mu.name END,
            coalesce(fp.modifier, ''), coalesce(fp.portion_description, ''), fp.gram_weight
        FROM fp JOIN food USING (fdc_id) LEFT JOIN mu ON mu.id = fp.measure_unit_id
        WHERE fp.gram_weight > 0;
    CREATE INDEX portion_fdc ON portion (fdc_id);
    CREATE TABLE release (dataset TEXT, file TEXT);
    INSERT INTO release VALUES ('SR Legacy', '${FDC_SR}'), ('Foundation', '${FDC_FOUNDATION}');
    VACUUM;
    SQL
        rm -rf "$tmp"
        mv "${db}.part" "$db"
        printf '%s\n' "$db"
    }
  nutrition/nutrition.ts: |
    #!/usr/bin/env tsx
    // nutrition's data half: USDA candidates for a food, and per-serving nutrition for
    // each recipe from its parsed ingredients. No network: the USDA database (lib/fdc.sh)
    // and the files bash hands it. The model call between the two steps is bash's
    // (scripts/run.sh, through lib/model.sh).
    //
    //   nutrition.ts candidates <db> < foods.json        each food with its top 20 USDA foods
    //   nutrition.ts compute <db> <recipes.json> <foods.json> <outdir> <run>
    //        results.json (each recipe: ready or not, why, per-serving numbers, inputs hash)
    //        and report.md in <outdir>; the summary line on stdout
    import { DatabaseSync } from "node:sqlite";
    import { createHash } from "node:crypto";
    import { readFileSync, writeFileSync } from "node:fs";

    export type Portion = { amount: number; unit: string; modifier: string; description: string; grams: number };
    export type Unit = { name?: string; abbreviation?: string; pluralName?: string;
        standardQuantity?: number | null; standardUnit?: string | null } | null;
    export type Mapping = { name?: string; fdc?: number | null; usda?: string; dataset?: string; confidence?: string;
        reason?: string; status?: string; grams_each?: number | null; grams_per_ml?: number | null };
    export type Grams = { grams: number; rule: string } | { grams: null; rule: string };

    const ML: Record<string, number> = { milliliter: 1, liter: 1000, teaspoon: 4.93, tablespoon: 14.79,
        cup: 236.6, fluid_ounce: 29.57, pint: 473.2, quart: 946.4, gallon: 3785, pinch: 0.31, dash: 0.62 };
    const G: Record<string, number> = { milligram: 0.001, gram: 1, kilogram: 1000, ounce: 28.35, pound: 453.6 };
    // Spellings in a unit's name or abbreviation, and in USDA's portion modifiers.
    const SAME: Record<string, string> = { ml: "milliliter", l: "liter", tsp: "teaspoon", t: "teaspoon",
        tbsp: "tablespoon", tbs: "tablespoon", tbl: "tablespoon", c: "cup", "fl oz": "fluid_ounce",
        "fluid ounce": "fluid_ounce", "fl_oz": "fluid_ounce", pt: "pint", qt: "quart", gal: "gallon",
        mg: "milligram", g: "gram", kg: "kilogram", oz: "ounce", lb: "pound", lbs: "pound" };
    const canon = (s = "") => { const w = s.toLowerCase().trim().replace(/\.$/, "").replace(/s$/, "");
        return SAME[s.toLowerCase().trim()] ?? SAME[w] ?? w.replace(/ /g, "_"); };
    const LIQUID = /\b(milk|juice|broth|stock|water|oil|vinegar|sauce|cream|wine|beer|syrup|buttermilk)\b/i;
    const CONTAINER = /^(can|jar|bag|box|package|pack|packet|bottle|carton|container|tub)$/;

    // The measure a USDA portion is: "cup", "tablespoon", "large", "clove". Foundation names
    // it in unit; SR Legacy in modifier, often with more after it ("cup, chopped", "large (2-1/4\" dia)").
    function measureOf(p: Portion): string {
        const u = (p.unit && p.unit !== "undetermined" ? p.unit : p.modifier).split(/[,(]/)[0].trim();
        // "fl oz" and "extra large" are measures whole; "cup pieces" and "cup sliced" are a cup.
        const whole = canon(u), first = canon(u.split(" ")[0]);
        return whole in ML || whole in G || !(first in ML || first in G) ? whole : first;
    }

    // toGrams: the weight of one ingredient line, by the first rule that fits, and which.
    export function toGrams(quantity: number, unit: Unit, m: Mapping, portions: Portion[], text = ""): Grams {
        if (!(quantity > 0)) return { grams: null, rule: "no quantity" };
        let name = canon(unit?.name ?? ""), q = quantity;
        // Mealie's own unit says what it is in a standard one ("tablespoon" is 0.5 fluid_ounce).
        if (unit?.standardQuantity && unit.standardUnit && !(name in G) && !(name in ML)) {
            q = quantity * unit.standardQuantity; name = canon(unit.standardUnit);
        }
        if (!(name in G) && !(name in ML)) name = canon(unit?.abbreviation ?? "") in G || canon(unit?.abbreviation ?? "") in ML
            ? canon(unit?.abbreviation ?? "") : name;
        if (name in G) {
            const g = q * G[name];
            if (name === "ounce" && LIQUID.test(m.usda ?? m.name ?? "")) return { grams: g, rule: "mass (oz of a liquid: check)" };
            return { grams: g, rule: "mass" };
        }
        if (name in ML) {
            const ml = q * ML[name];
            if (m.grams_per_ml) return { grams: ml * m.grams_per_ml, rule: "volume, your grams_per_ml" };
            const vol = portions.filter((p) => measureOf(p) in ML);
            const same = vol.find((p) => measureOf(p) === name) ?? vol[0];
            if (same) return { grams: ml * same.grams / (same.amount * ML[measureOf(same)]),
                rule: `volume, USDA "${same.amount} ${same.unit || same.modifier}" = ${same.grams} g` };
            return { grams: null, rule: "volume, and USDA lists no volume for this food" };
        }
        // A count: "2 eggs", "1 large onion", "3 cloves garlic", "1 can".
        if (m.grams_each) return { grams: q * m.grams_each, rule: "count, your grams_each" };
        // A container the line weighs: "1 (15 oz) can", "2- 3oz pkg", "12 oz bag".
        const net = CONTAINER.test(name) ? text.match(/(\d*\.?\d+)\s*-?\s*(oz|ounces?|lbs?|pounds?|g|grams?|ml|l|liters?)\b/i) : null;
        if (net) { const u = canon(net[2]), each = +net[1] * (G[u] ?? ML[u] ?? 0);
            if (each) return { grams: q * each, rule: `count, the line says ${net[1]} ${net[2]} each` }; }
        const counted = portions.filter((p) => !(measureOf(p) in ML) && !(measureOf(p) in G));
        // A size the line says ("2 large eggs") before the unit, then the unit, then medium.
        const size = (text.toLowerCase().match(/\b(extra large|jumbo|large|medium|small)\b/) ?? [])[1];
        const pick = (size ? counted.find((p) => measureOf(p) === canon(size)) : undefined)
            ?? (name ? counted.find((p) => measureOf(p) === name || p.modifier.toLowerCase().startsWith(name)) : undefined)
            ?? (!name || ["whole", "each", "piece", "medium", "item"].includes(name)
                ? counted.find((p) => measureOf(p) === "medium") ?? counted.find((p) => /^(each|whole|fruit|item|piece|large)/.test(measureOf(p)))
                    ?? counted.find((p) => p.amount === 1 && p.grams > 0)
                : undefined);
        if (pick) return { grams: q * pick.grams / pick.amount, rule: `count, USDA "${pick.amount} ${pick.modifier || pick.unit}" = ${pick.grams} g` };
        return { grams: null, rule: name ? `"${unit?.name}" is not a weight USDA lists for this food` : "a count, and USDA lists no size for this food" };
    }

    // Food takes up only a little of the oil it is fried in: a line that says it is for frying, or a cup or
    // more of oil or shortening in a recipe whose steps fry, or two cups or more in any, counts at a tenth.
    export const FRIED_SHARE = 0.1;
    export function fryingOil(text: string, usda: string, grams: number, steps: string): boolean {
        if (/\b(for|to) (deep[- ]?)?fry(ing)?\b|\bdeep[- ]?fry/i.test(text)) return true;
        return /^(oil|shortening|lard)\b/i.test(usda) && (grams >= 400 || (grams >= 200 && /\bfr(y|ied|ying)\b|\bfryer\b/i.test(steps)));
    }

    const KEYS = ["calories", "protein", "fat", "saturated", "trans", "mono", "poly", "carbohydrate", "fiber",
        "sugar", "cholesterol", "sodium", "water"] as const;
    type Totals = Record<(typeof KEYS)[number], number>;
    const zero = (): Totals => Object.fromEntries(KEYS.map((k) => [k, 0])) as Totals;

    // Mealie's field names, per serving: whole kcal and mg, grams to one decimal.
    export function mealieNutrition(t: Totals): Record<string, string> {
        const g = (n: number) => (Math.round(n * 10) / 10).toString(), w = (n: number) => Math.round(n).toString();
        return { calories: w(t.calories), proteinContent: g(t.protein), fatContent: g(t.fat),
            saturatedFatContent: g(t.saturated), transFatContent: g(t.trans), unsaturatedFatContent: g(t.mono + t.poly),
            carbohydrateContent: g(t.carbohydrate), fiberContent: g(t.fiber), sugarContent: g(t.sugar),
            cholesterolContent: w(t.cholesterol), sodiumContent: w(t.sodium) };
    }

    // The recipe's macro tag, which the Mealie userscript draws as a bar:
    // grams a serving as Mealie's nutrition has them (carbs is all of them, fiber and sugar
    // included), and the share of the serving's weight that is water.
    export const MACRO_TAG = /^macros /;
    export function macroTag(n: Record<string, string>, waterShare: number): string {
        return `macros fiber ${n.fiberContent} protein ${n.proteinContent} fat ${n.fatContent} carbs ${n.carbohydrateContent}`
            + ` sugar ${n.sugarContent} water ${Math.round(100 * waterShare)}%`;
    }

    // What a recipe came with against what a run works out: the five fields worth comparing,
    // each marked off when the two are more than 25% apart (of the larger).
    export const COMPARE = [["calories", "kcal"], ["proteinContent", "protein g"], ["fatContent", "fat g"],
        ["carbohydrateContent", "carbs g"], ["sodiumContent", "sodium mg"]] as const;
    // Mealie keeps each as text, as the site gave it: "350", "350 kcal", "12.5 g", "".
    export const num = (v: unknown) => { const n = parseFloat(String(v ?? "").replace(/,/g, "")); return Number.isFinite(n) ? n : null; };
    export function compare(old: Record<string, unknown> = {}, now: Record<string, string> | null = null) {
        return COMPARE.map(([k]) => {
            const a = num(old[k]), b = now ? num(now[k]) : null;
            return { key: k, old: a, new: b, off: a !== null && b !== null && Math.max(a, b) > 0 && Math.abs(a - b) / Math.max(a, b) > 0.25 };
        });
    }

    const PREP = /\b(fresh|freshly|chopped|diced|minced|sliced|grated|shredded|whole|large|small|medium|crushed|peeled|grilled|cooked|optional|to taste|finely|roughly|thinly)\b/g;
    // A word's stem as a prefix: "tomatoes" and "tomato" both match "tomato"*, "berries" "berr"*.
    const stem = (w: string) => w.replace(/ies$/, "").replace(/oes$/, "o").replace(/(ch|sh|x)es$/, "$1").replace(/([^s])s$/, "$1");
    function ftsQuery(name: string, any = false): string {
        const words = name.toLowerCase().replace(PREP, " ").replace(/[^a-z ]/g, " ").split(/\s+/).filter((w) => w.length > 1);
        return words.map((w) => `"${stem(w)}"*`).join(any ? " OR " : " ");
    }

    function candidates(db: DatabaseSync, name: string) {
        // The 10 best of each dataset (Foundation alone would crowd out SR Legacy's staples),
        // one per description (Foundation lists some foods twice), only foods with an energy value.
        const q = db.prepare(`SELECT fdc, dataset, description FROM (
                SELECT min(f.fdc_id) fdc, f.dataset, f.description, min(rank) r,
                    row_number() OVER (PARTITION BY f.dataset ORDER BY min(rank)) n
                FROM food_fts JOIN food f ON f.fdc_id = food_fts.rowid
                JOIN nutrient k ON k.fdc_id = f.fdc_id AND k.key = 'calories'
                WHERE food_fts MATCH ? GROUP BY f.dataset, f.description)
            WHERE n <= 10 ORDER BY dataset = 'Foundation' DESC, r`);
        for (const any of [false, true]) {
            const m = ftsQuery(name, any);
            if (!m) return [];
            const rows = q.all(m);
            if (rows.length) return rows;
        }
        return [];
    }

    function compute(db: DatabaseSync, recipes: any[], foods: Record<string, Mapping>, outdir: string, run: string) {
        const per100 = db.prepare("SELECT key, per100g FROM nutrient WHERE fdc_id = ?");
        const portionRows = db.prepare("SELECT amount, unit, modifier, description, grams FROM portion WHERE fdc_id = ?");
        // Most Foundation foods list few household measures (a cup, a clove, "large"), so the same
        // food in SR Legacy lends its own, after the food's: the best SR Legacy match for the description.
        const srWithPortions = db.prepare(`SELECT f.fdc_id FROM food_fts JOIN food f ON f.fdc_id = food_fts.rowid
            WHERE food_fts MATCH ? AND f.dataset = 'SR Legacy' AND EXISTS (SELECT 1 FROM portion p WHERE p.fdc_id = f.fdc_id)
            ORDER BY rank LIMIT 1`);
        const borrowed = new Map<number, Portion[]>();
        const portionsOf = (fdc: number): Portion[] => {
            const own = portionRows.all(fdc) as Portion[];
            if (!borrowed.has(fdc)) {
                const d = (db.prepare("SELECT description FROM food WHERE fdc_id = ?").get(fdc) as any)?.description ?? "";
                const q = ftsQuery(d, true);
                const sr = q ? srWithPortions.get(q) as { fdc_id: number } | undefined : undefined;
                borrowed.set(fdc, sr ? portionRows.all(sr.fdc_id) as Portion[] : []);
            }
            return [...own, ...borrowed.get(fdc)!];
        };
        const release = (db.prepare("SELECT group_concat(file, ' ') r FROM release").get() as any).r;
        const results: any[] = [];
        for (const r of recipes) {
            const lines = r.recipeIngredient ?? [];
            // "1 Cup Flour" alone is the line Mealie puts in a new recipe, not an ingredient.
            if (lines.length === 1 && /^1 cup flour$/i.test((lines[0].originalText || lines[0].note || "").trim())) {
                results.push({ slug: r.slug, name: r.name, status: "empty" }); continue; }
            if (!lines.some((l: any) => l.food)) { results.push({ slug: r.slug, name: r.name, status: "unparsed" }); continue; }
            // Mealie gives every recipe a yield of 1 until someone sets one: that alone is not a count.
            const yieldSet = r.recipeYieldQuantity > 1 || (r.recipeYieldQuantity > 0 && String(r.recipeYield ?? "").trim() !== "");
            const servings = r.recipeServings > 0 ? r.recipeServings : yieldSet ? r.recipeYieldQuantity : 0;
            const total = zero(), rows: any[] = [], gaps: string[] = [], excluded: string[] = [];
            let weight = 0;  // grams counted, for the water share
            const steps = (r.recipeInstructions ?? []).map((s: any) => s.text ?? "").join(" ");
            for (const l of lines) {
                const text = l.originalText || l.display || l.note || "";
                if (!l.food && !(l.quantity > 0)) { if (text.trim()) excluded.push(text); continue; }
                if (l.referencedRecipe) { gaps.push(`${text}: is another recipe (not added up yet)`); continue; }
                if (!l.food) { gaps.push(`${text}: no food parsed`); continue; }
                const m = foods[l.food.id] ?? {};
                if (m.status === "ignore") {
                    // Water and ice carry no nutrition, but they are the serving's water.
                    const w = /^(water|ice)$/i.test(l.food.name) ? toGrams(l.quantity, l.unit, { grams_per_ml: 1 }, [], text).grams : null;
                    if (w) { total.water += w; weight += w; }
                    rows.push({ text, food: l.food.name, ignored: true }); continue;
                }
                if (m.status !== "approved" || !m.fdc) { gaps.push(`${text}: ${l.food.name} is ${m.status ? m.status : "not matched yet"}`); continue; }
                const g = toGrams(l.quantity, l.unit, m, portionsOf(m.fdc), text);
                if (g.grams === null) {
                    if (g.rule === "no quantity") excluded.push(text); else gaps.push(`${text}: ${g.rule}`);
                    continue;
                }
                if (fryingOil(text, m.usda ?? "", g.grams, steps)) { g.grams *= FRIED_SHARE; g.rule += ", frying oil: a tenth counted"; }
                const n = zero();
                for (const { key, per100g } of per100.all(m.fdc) as any[]) n[key as keyof Totals] = per100g * g.grams / 100;
                for (const k of KEYS) total[k] += n[k];
                weight += g.grams;
                rows.push({ text, food: l.food.name, usda: m.usda, grams: Math.round(g.grams), rule: g.rule, calories: Math.round(n.calories) });
            }
            const perServing = zero();
            if (servings) for (const k of KEYS) perServing[k] = total[k] / servings;
            const flags: string[] = [];
            if (servings && rows.length && perServing.calories > 2000) flags.push(`${Math.round(perServing.calories)} kcal a serving`);
            if (servings && rows.length && perServing.calories < 20) flags.push(`${Math.round(perServing.calories)} kcal a serving`);
            const top = rows.filter((x) => !x.ignored).sort((a, b) => b.calories - a.calories)[0];
            if (top && total.calories > 0 && top.calories / total.calories > 0.7)
                flags.push(`"${top.text}" is ${Math.round(100 * top.calories / total.calories)}% of the calories`);
            const counted = rows.some((x) => !x.ignored);
            const why = [...gaps, ...(counted ? [] : ["nothing in it to count"]), ...(servings ? [] : ["no servings and no yield"]), ...(r.settings?.locked ? ["locked in Mealie"] : []), ...flags];
            const used = Object.fromEntries(lines.filter((l: any) => l.food).map((l: any) => [l.food.id, foods[l.food.id] ?? null]));
            const hash = createHash("sha256").update(JSON.stringify([lines.map((l: any) =>
                [l.quantity, l.unit?.id, l.food?.id, l.referencedRecipe?.id]), used, r.recipeServings, r.recipeYieldQuantity, release])).digest("hex");
            const nutrition = servings && counted ? mealieNutrition(perServing) : null;
            results.push({ slug: r.slug, name: r.name, status: why.length ? "review" : "ready", why, gaps, flags, excluded,
                servings, servings_from: r.recipeServings > 0 ? "servings" : servings ? "yield" : null,
                old: r.nutrition ?? {}, nutrition, tag: nutrition && weight > 0 ? macroTag(nutrition, total.water / weight) : null,
                lines: rows, hash });
        }
        writeFileSync(`${outdir}/results.json`, JSON.stringify({ run, release, recipes: results }, null, 1));
        writeFileSync(`${outdir}/report.md`, report(run, release, results, foods));
        const c = (s: string) => results.filter((x) => x.status === s).length;
        const open = Object.values(foods).filter((m) => m.status !== "approved" && m.status !== "ignore").length;
        console.log(`nutrition ${run}: ${c("ready")} ready to write, ${c("review")} to review, ${c("unparsed")} not parsed yet; ${open} foods not approved`);
    }

    function report(run: string, release: string, results: any[], foods: Record<string, Mapping>): string {
        const out: string[] = [`# Nutrition dry run ${run}`, "",
            `Nothing was written to Mealie. USDA data: ${release}. Values are for the ingredients as listed (mostly raw):`,
            "no cooking losses, no oil absorbed in frying, no marinade left behind. An estimate, not a label.", ""];
        const c = (s: string) => results.filter((x) => x.status === s);
        const open = Object.entries(foods).filter(([, m]) => m.status !== "approved" && m.status !== "ignore");
        out.push(`**${c("ready").length} ready to write, ${c("review").length} to review, ${c("unparsed").length} not parsed yet, ${c("empty").length} with only Mealie's placeholder ingredient; ${open.length} foods not approved.**`, "");
        const row = (m: Mapping) => `| ${m.name} | ${m.usda ?? "none"} | ${m.confidence ?? ""} | ${m.status} | ${(m.reason ?? "").replace(/\|/g, "/")} |`;
        const fresh = Object.values(foods).filter((m) => m.status === "proposed" || m.status === "no match"
            || (m.status === "approved" && m.confidence === "high"));
        out.push("## 1. Food matches", "", "Low and medium need your answer; high ones are approved already, listed so you can reverse one.", "",
            "| Mealie food | USDA food | Confidence | Status | Reason |", "|---|---|---|---|---|",
            ...fresh.sort((a, b) => ["low", "medium", "high"].indexOf(a.confidence ?? "low") - ["low", "medium", "high"].indexOf(b.confidence ?? "low")).map(row), "");
        out.push("## 2. Lines that could not be counted", "");
        for (const r of c("review").filter((x) => x.gaps.length)) out.push(`- **${r.name}**`, ...r.gaps.map((g: string) => `  - ${g}`));
        out.push("", "Left out of the totals (no quantity, such as \"to taste\"):", "");
        for (const r of results.filter((x) => x.excluded?.length)) out.push(`- ${r.name}: ${r.excluded.join("; ")}`);
        out.push("", "## 3. Recipes with no servings", "");
        for (const r of results.filter((x) => x.status !== "unparsed" && !x.servings)) out.push(`- ${r.name}`);
        for (const r of results.filter((x) => x.servings_from === "yield")) out.push(`- ${r.name}: divided by its yield, ${r.servings}`);
        out.push("", "## 4. Recipes that already have nutrition in Mealie", "",
            "What the recipe came with, then what this run works out, per serving. Over 25% apart is marked **!**.", "",
            `| Recipe | ${COMPARE.map(([, label]) => label).join(" | ")} |`, `|---|${COMPARE.map(() => "---").join("|")}|`);
        for (const r of results.filter((x) => Object.values(x.old ?? {}).some((v) => num(v) !== null))) {
            const d = compare(r.old, r.nutrition);
            out.push(`| ${r.name} | ${d.map((c) => `${c.old ?? "-"} / ${c.new ?? "-"}${c.off ? " **!**" : ""}`).join(" | ")} |`);
        }
        out.push("", "## 5. Outliers", "");
        for (const r of results.filter((x) => x.flags?.length)) out.push(`- **${r.name}**: ${r.flags.join("; ")}`);
        out.push("", "## 6. A sample of complete recipes", "");
        for (const r of c("ready").slice(0, 5)) {
            out.push(`### ${r.name} (per serving, ${r.servings} ${r.servings_from})`, "",
                Object.entries(r.nutrition).map(([k, v]) => `${k} ${v}`).join(" · "), "",
                "| Line | USDA food | Grams | kcal | How |", "|---|---|---|---|---|",
                ...r.lines.map((l: any) => l.ignored ? `| ${l.text} | (ignored) | | | |` : `| ${l.text} | ${l.usda} | ${l.grams} | ${l.calories} | ${l.rule} |`), "");
        }
        return out.join("\n") + "\n";
    }

    if (process.argv[1]?.endsWith("nutrition.ts")) {
        const [cmd, dbPath, ...rest] = process.argv.slice(2);
        const db = new DatabaseSync(dbPath, { readOnly: true });
        if (cmd === "candidates") {
            const foods = JSON.parse(readFileSync(0, "utf8"));
            console.log(JSON.stringify(foods.map((f: any) => ({ ...f, candidates: candidates(db, f.name) }))));
        } else if (cmd === "compute") {
            const [recipes, foods, outdir, run] = rest;
            compute(db, JSON.parse(readFileSync(recipes, "utf8")), JSON.parse(readFileSync(foods, "utf8")) ?? {}, outdir, run);
        } else {
            console.error("usage: nutrition.ts candidates|compute <db> ..."); process.exit(2);
        }
    }
scripts:
  run.sh: |
    #!/usr/bin/env bash
    # nutrition's run, a dry run unless NUTRITION_WRITE=yes (the write is at the end). Per-serving nutrition for
    # every recipe whose ingredients are parsed (or NUTRITION_SLUG's), from USDA data
    # kept on the stack (lib/fdc.sh). Each distinct Mealie food is matched once: the
    # chat model picks from the USDA foods the database finds for it, and the answer
    # goes in store/nutrition/foods.yml, approved when the model is sure, proposed
    # otherwise, for you to approve or correct there. A recipe is ready only when every
    # line it has a quantity for is counted. The report and results are in
    # workspace/ai/nutrition/<run>/.
    set -euo pipefail
    source ".decree/lib/mealie.sh"
    source ".decree/lib/model.sh"
    source ".decree/lib/fdc.sh"
    mealie_ready
    # One model call a food; a model busy with other runs can take minutes to answer.
    export MODEL_TIMEOUT="${MODEL_TIMEOUT:-600}"
    lib=".decree/lib/nutrition/nutrition.ts"
    foods_yml="${DECREE_STATE_DIR}/foods.yml"
    [ -s "$foods_yml" ] || echo '{}' >"$foods_yml"
    db="$(fdc_db)"
    run="$(date +%Y%m%d-%H%M%S)"
    out="${NUTRITION_OUT:-/workspace/ai/nutrition}/${run}"
    mkdir -p "$out"
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT

    # NUTRITION_RECIPES: a file of recipes in Mealie's shape to read in place of Mealie (for checking).
    if [ -n "${NUTRITION_RECIPES:-}" ]; then cp "$NUTRITION_RECIPES" "${tmp}/recipes.json"
    else
        if [ -n "${DECREE_DATA_NUTRITION_SLUG:-}" ]; then slugs="$(tr -s ' ' '\n' <<<"$DECREE_DATA_NUTRITION_SLUG")"
        else slugs="$(mealie GET '/recipes?perPage=-1' | jq -r '.items[].slug')"; fi
        while read -r slug; do mealie GET "/recipes/${slug}"; done <<<"$slugs" | jq -s . >"${tmp}/recipes.json"
    fi

    # The foods to match: each parsed food no row in foods.yml has yet, with up to three
    # of the lines it is in. Water and ice carry nothing, so they are ignored unasked.
    yq -o=json '.' "$foods_yml" >"${tmp}/foods.json"
    jq -c --slurpfile known "${tmp}/foods.json" '[.[] | .recipeIngredient[]? | select(.food)
        | {id: .food.id, name: .food.name, line: (.originalText // .display // .note)}]
        | group_by(.id) | map({id: .[0].id, name: .[0].name, lines: (map(.line) | unique | .[0:3])})
        | map(select($known[0][.id] == null))' "${tmp}/recipes.json" >"${tmp}/new.json"

    set_food() {  # set_food <id> <json>: one row of foods.yml
        ID="$1" ROW="$(printf '%s' "$2" | yq -P .)" yq -i '.[strenv(ID)] = (strenv(ROW) | from_yaml)' "$foods_yml"
    }
    system='You match a recipe ingredient to one USDA food. Pick from the numbered candidates only, by these rules: the plain raw or as-purchased form over a prepared dish; the form the recipe uses (canned, dried, frozen, cooked) when its lines say so; Foundation over SR Legacy when both describe the same food; never a branded or restaurant item. If none fits, answer none.
    Reply with JSON only: {"fdc": <the candidate'"'"'s fdc number, or null>, "confidence": "high" | "medium" | "low", "reason": "<one line>"}'
    ask() {  # ask <food with candidates>: the model's pick, as JSON, or nothing
        model_chat "$system" "$(jq -r '"Ingredient: \(.name)\nLines it is in:\n\(.lines | map("- " + .) | join("\n"))\n\nCandidates:\n"
            + (.candidates | map("\(.fdc) (\(.dataset)): \(.description)") | join("\n"))' <<<"$1")" 2>/dev/null |
            sed -n '/{/,/}/p' | jq -c '.' 2>/dev/null | tail -1 || true
    }
    today="$(date +%F)"
    jq -c '.[] | select(.name | ascii_downcase | test("^(water|ice|ice cubes?)$"))' "${tmp}/new.json" | while read -r f; do
        set_food "$(jq -r .id <<<"$f")" "$(jq -c --arg d "$today" '{name, status: "ignore", reason: "carries no nutrition", updated: $d}' <<<"$f")"
    done
    jq -c '[.[] | select(.name | ascii_downcase | test("^(water|ice|ice cubes?)$") | not)]' "${tmp}/new.json" |
        tsx "$lib" candidates "$db" | jq -c '.[]' | while read -r f; do
        id="$(jq -r .id <<<"$f")"
        if [ "$(jq '.candidates | length' <<<"$f")" -eq 0 ]; then
            set_food "$id" "$(jq -c --arg d "$today" '{name, fdc: null, status: "no match", reason: "USDA has no food by this name", updated: $d}' <<<"$f")"
            continue
        fi
        pick="$(ask "$f")"
        # A weak pick from a short name ("flour") is often USDA's ranking, not USDA's data: the
        # model names the food as USDA would, and picks again from what that finds.
        if [ "$(jq -r '(.fdc != null) and (.confidence == "high" or .confidence == "medium")' <<<"${pick:-null}")" != true ]; then
            phrase="$(model_chat 'Name this recipe ingredient as the USDA food database would, in a few plain words (for flour: wheat flour white all-purpose). Reply with the words only.' \
                "$(jq -r '"\(.name)\n\(.lines | join("\n"))"' <<<"$f")" 2>/dev/null | head -1 | tr -cd '[:alnum:] ,%-' || true)"
            f2="$(jq -c --arg q "$phrase" '[{id, name: $q, lines}]' <<<"$f" | tsx "$lib" candidates "$db" |
                jq -c --argjson f "$f" '.[0] | $f + {candidates: .candidates}')"
            if [ -n "$phrase" ] && [ "$(jq '.candidates | length' <<<"$f2")" -gt 0 ]; then
                pick2="$(ask "$f2")"
                if [ "$(jq -r '(.fdc != null) and (.confidence == "high" or .confidence == "medium")' <<<"${pick2:-null}")" = true ]; then
                    f="$f2"; pick="$pick2"
                fi
            fi
        fi
        row="$(jq -c --arg d "$today" --argjson p "${pick:-null}" '
            ($p.fdc // null) as $id | ([.candidates[] | select(.fdc == $id)][0]) as $c
            | if $p == null then {name, status: "proposed", confidence: "low", reason: "the model gave no answer"}
              elif $id == null then {name, fdc: null, status: "no match", confidence: $p.confidence, reason: $p.reason}
              elif $c == null then {name, status: "proposed", confidence: "low", reason: "the model named \($id), not a candidate"}
              else {name, fdc: $c.fdc, usda: $c.description, dataset: $c.dataset, confidence: $p.confidence, reason: $p.reason,
                    status: (if $p.confidence == "high" then "approved" else "proposed" end)} end
            + {updated: $d}' <<<"$f")"
        set_food "$id" "$row"
    done

    yq -o=json '.' "$foods_yml" >"${tmp}/foods.json"
    tsx "$lib" compute "$db" "${tmp}/recipes.json" "${tmp}/foods.json" "$out" "$run"
    echo "report: ${out}/report.md"
    [ "${DECREE_DATA_NUTRITION_WRITE:-}" = yes ] || exit 0

    # The write: each ready recipe whose numbers or macro tag differ from Mealie's. The whole
    # recipe is backed up first, to ${out}/backup/<slug>.json; one PATCH sets its nutrition,
    # turns on showNutrition (its other settings sent back as they were) and puts its macro
    # tag ("macros fiber 4.1 protein ...", made once a set of numbers, kept after) in place of
    # any older one; a GET checks them and that nothing else moved (but dateUpdated, and the
    # step ids Mealie renumbers on any save). A locked recipe is left alone. Three failures
    # stop the run. An older macro tag no recipe has is left in Mealie's tag list.
    # Undo: .decree/lib/nutrition/restore.sh ${out}/backup [slug...]
    mkdir -p "${out}/backup"
    written=0 same=0 failed=0
    known_tags="$(mealie GET '/organizers/tags?perPage=-1' | jq -c '[.items[] | {id, name, slug}]')"
    tag_for() {  # tag_for <name>: sets tag to Mealie's tag by that name, made when there is none
        local t
        t="$(jq -c --arg n "$1" 'map(select(.name == $n))[0] // empty' <<<"$known_tags")"
        if [ -z "$t" ]; then
            t="$(mealie POST /organizers/tags "$(jq -cn --arg n "$1" '{name: $n}')" | jq -c '{id, name, slug}')"
            known_tags="$(jq -c --argjson t "$t" '. + [$t]' <<<"$known_tags")"
        fi
        tag="$t"
    }
    while read -r r; do
        slug="$(jq -r .slug <<<"$r")"
        recipe="$(mealie GET "/recipes/${slug}")"
        if jq -e '.settings.locked' <<<"$recipe" >/dev/null; then echo "${slug}: locked, left alone"; continue; fi
        if [ "$(jq -cS '.nutrition // {} | with_entries(select(.value != null and .value != ""))' <<<"$recipe")" = "$(jq -cS '.nutrition' <<<"$r")" ] \
            && jq -e '.settings.showNutrition' <<<"$recipe" >/dev/null \
            && [ "$(jq -c '[.tags[]?.name | select(startswith("macros "))]' <<<"$recipe")" = "$(jq -c '[.tag // empty]' <<<"$r")" ]; then
            same=$((same + 1)); continue; fi
        printf '%s\n' "$recipe" >"${out}/backup/${slug}.json"
        tag=null name="$(jq -r '.tag // empty' <<<"$r")"
        [ -z "$name" ] || tag_for "$name"
        patch="$(jq -c --argjson r "$r" --argjson t "$tag" '{nutrition: $r.nutrition, settings: (.settings + {showNutrition: true}),
            tags: ([$t // empty] + [.tags[]? | select(.name | startswith("macros ") | not)])}' <<<"$recipe")"
        after="$(mealie PATCH "/recipes/${slug}" "$patch" >/dev/null && mealie GET "/recipes/${slug}")" || after=""
        off="$(jq -n --argjson a "$recipe" --argjson b "${after:-null}" --argjson r "$r" '
            # Mealie renumbers steps, and an ingredient no step links to, on any save.
            def rest: [.recipeInstructions[]?.ingredientReferences[]?.referenceId] as $linked
                | del(.nutrition, .settings.showNutrition, .tags, .dateUpdated, .updatedAt, .updateAt) | (.recipeInstructions[]? |= del(.id))
                | (.recipeIngredient[]? |= (.referenceId as $i | if any($linked[]; . == $i) then . else del(.referenceId) end));
            def others: [.tags[]?.name | select(startswith("macros ") | not)] | sort;
            if $b == null then ["no answer from Mealie"] else
            [($r.nutrition | to_entries[] | select($b.nutrition[.key] != .value) | "nutrition.\(.key)"),
             (if $b.settings.showNutrition then empty else "settings.showNutrition" end),
             (if [$b.tags[]?.name | select(startswith("macros "))] == [$r.tag // empty] and ($b | others) == ($a | others) then empty else "tags" end),
             ($a | rest | [paths(scalars)]) as $p | $p[] as $q | select(($a | rest | getpath($q)) != ($b | rest | getpath($q))) | $q | map(tostring) | join(".")] end
            | .[0:5]')"
        if [ "$off" = "[]" ]; then echo "${slug}: written, checked"; written=$((written + 1))
        else
            echo "${slug}: FAILED, differs in ${off}; restore with .decree/lib/nutrition/restore.sh ${out}/backup ${slug}" >&2
            failed=$((failed + 1)); [ "$failed" -lt 3 ] || { echo "three failures: stopping" >&2; break; }
        fi
    done < <(jq -c '.recipes[] | select(.status == "ready")' "${out}/results.json")
    echo "nutrition ${run}: ${written} written, ${same} already so, ${failed} failed; backups in ${out}/backup"
    [ "$failed" -eq 0 ]
state:
  foods.yml: |
    # Each Mealie food's USDA match, keyed by the Mealie food's id. A run adds the foods
    # it has not seen: approved when the model was sure, proposed when not, "no match"
    # when USDA has nothing. A recipe is counted only from approved and ignore rows.
    #
    #   status        approved | proposed | rejected | no match | ignore (water, ice)
    #   fdc, usda     the USDA food (its FoodData Central id and description)
    #   grams_each    optional: what one weighs, for a count USDA gives no size for ("1 can")
    #   grams_per_ml  optional: its density, for a volume USDA gives no weight for
    #
    # To correct a match, put another fdc and usda (search fdc.nal.usda.gov), status approved.
---
# nutrition

Each Mealie recipe's nutrition per serving, worked out from its parsed ingredients and USDA
FoodData Central (SR Legacy and Foundation Foods, downloaded once and kept on the stack). A run
is a dry run unless `NUTRITION_WRITE=yes`: it writes nothing to Mealie, only a report in
`workspace/ai/nutrition/<run>/`. With it, each ready recipe's nutrition and macro tag (`macros fiber
... water 89%`, which the Mealie userscript draws as a bar) are written, backed up
first to `<run>/backup/`, which `.decree/lib/nutrition/restore.sh <run>/backup` puts back.
Each food is matched to a USDA food once, by the chat model from the foods the database finds,
and kept in `store/nutrition/foods.yml` for you to approve or correct.

    docker exec automation decree emit --machine nutrition </dev/null
