#!/usr/bin/env bash
# test-nutrition.sh — the nutrition plugin's weights and totals, with no database:
# USDA's own portion rows for five foods, written here, and lib/nutrition/nutrition.ts
# as the stack installs it.
#
#   mass      1 lb ground beef is 453.6 g; an ounce of a liquid is flagged
#   volume    1 cup flour is USDA's cup (125 g); 1 tbsp butter is USDA's tbsp (14.2 g)
#   count     2 large eggs are two USDA large (100 g), not medium; 3 cloves garlic 9 g
#   standard  a pint (Mealie: 2 cups) of flour is two of USDA's cups; USDA's "cup pieces" is a cup
#   gaps      "salt to taste" has no quantity; 1 can of a food USDA sizes no can is a gap;
#             a person's grams_each counts it
#   fields    per-serving numbers in Mealie's field names, rounded, unsaturated summed
#   tag       the macro tag, in the shape the Mealie userscript draws as a bar
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
[[ -f "${REPO_DIR}/.env.exist.shared" ]] || REPO_DIR="/repo"
TSX="$(command -v tsx || echo /opt/decree/node_modules/.bin/tsx)"
for _t in node jq "$TSX"; do
    command -v "$_t" >/dev/null 2>&1 || { echo "skipped — ${_t} not available (run inside existential-adhoc)"; exit 0; }
done
node -e 'require("node:sqlite")' 2>/dev/null || { echo "skipped — this node has no node:sqlite"; exit 0; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
( source "${REPO_DIR}/src/utils/plugin.sh"; plugin_unpack nutrition "${TMP}/unpacked" ) >/dev/null

cat >"${TMP}/cases.ts" <<EOF
import { readFileSync } from "node:fs";
import { toGrams, mealieNutrition, compare, fryingOil, macroTag } from "${TMP}/unpacked/.decree/lib/nutrition/nutrition.ts";
const p = (modifier: string, grams: number, amount = 1) => ({ amount, unit: "", modifier, description: "", grams });
const flour = [p("cup", 125)], butter = [p("pat (1\" sq, 1/3\" high)", 5), p("tbsp", 14.2), p("cup", 227), p("stick", 113)];
const egg = [p("large", 50), p("extra large", 56), p("cup (4.86 large eggs)", 243), p("medium", 44), p("small", 38)];
const garlic = [p("cup", 136), p("tsp", 2.8), p("clove", 3), p("cloves", 9, 3)], beef = [p("oz", 113, 4)];
const mango = [p("cup pieces", 165), p("fruit without refuse", 336)];
const cup = { name: "cup", abbreviation: "c", standardQuantity: 1, standardUnit: "cup" };
const tbsp = { name: "tablespoon", abbreviation: "tbsp", standardQuantity: 0.5, standardUnit: "fluid_ounce" };
const pint = { name: "pint", abbreviation: "pt", standardQuantity: 2, standardUnit: "cup" };
const lb = { name: "pound", abbreviation: "lb", standardQuantity: 1, standardUnit: "pound" };
const oz = { name: "ounce", abbreviation: "oz", standardQuantity: 1, standardUnit: "ounce" };
const can = { name: "can", abbreviation: "", standardQuantity: null, standardUnit: null };
const clove = { name: "clove", abbreviation: "", standardQuantity: null, standardUnit: null };
const r = (g: any) => (g.grams === null ? null : Math.round(g.grams * 10) / 10);
const tag = macroTag(mealieNutrition({ calories: 401.6, protein: 25.04, fat: 15.26, saturated: 5, trans: 0.04, mono: 6.2,
    poly: 2.25, carbohydrate: 30.55, fiber: 4, sugar: 3.96, cholesterol: 70.4, sodium: 612.5, water: 200 }), 0.824);
console.log(JSON.stringify({
    beef: r(toGrams(1, lb, {}, beef)),
    milk_oz: toGrams(8, oz, { usda: "Milk, whole" }, []).rule,
    flour: r(toGrams(1, cup, {}, flour)),
    butter: r(toGrams(1, tbsp, {}, butter)),
    eggs: r(toGrams(2, null, {}, egg, "2 large eggs")),
    eggs_plain: r(toGrams(2, null, {}, egg, "2 eggs")),
    garlic: r(toGrams(3, clove, {}, garlic, "3 cloves garlic")),
    pint: r(toGrams(1, pint, {}, flour)),
    mango: r(toGrams(1, cup, {}, mango, "1 cup frozen mango")),
    salt: toGrams(0, null, {}, [], "salt to taste").rule,
    can: r(toGrams(1, can, {}, flour, "1 can flour")),
    can_each: r(toGrams(1, can, { grams_each: 425 }, [], "1 can black beans")),
    frying: [fryingOil("1 1/2 cups canola oil, for frying", "Oil, canola", 327, ""),
        fryingOil("3 cups shortening", "Shortening, household", 615, "Fry the chicken until golden"),
        fryingOil("1/2 cup vegetable oil", "Oil, vegetable", 109, "Fry the rice"),
        fryingOil("1 1/2 cups shortening", "Shortening, household", 300, "Cream with the sugar and bake"),
        fryingOil("3 cups shortening", "Shortening, household", 615, "")],
    fields: mealieNutrition({ calories: 401.6, protein: 25.04, fat: 15.26, saturated: 5, trans: 0.04, mono: 6.2, poly: 2.25,
        carbohydrate: 30.55, fiber: 4, sugar: 3.96, cholesterol: 70.4, sodium: 612.5 }),
    compared: compare({ calories: "350 kcal", proteinContent: "20 g", fatContent: "", carbohydrateContent: "1,000", sodiumContent: "500 mg" },
        { calories: "402", proteinContent: "30", fatContent: "15", carbohydrateContent: "31", sodiumContent: "613" }),
    tag,
    drawn: new RegExp(readFileSync("${REPO_DIR}/site/static/mealie-grocery-list.user.js", "utf8").match(/const MACROS = \/(.*)\/;/)![1]).test(tag),
}));
EOF
out="$(cd "$TMP" && "$TSX" cases.ts 2>&1)" || { echo "  FAIL  cases.ts ran"; echo "$out" | sed 's/^/        /'; exit 1; }

PASS=0; FAIL=0
check() {  # check <name> <jq filter> <expected>
    local got; got="$(jq -c "$2" <<<"$out")"
    if [ "$got" = "$3" ]; then printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1))
    else printf '  FAIL  %s\n        expected=%s got=%s\n' "$1" "$3" "$got"; FAIL=$((FAIL + 1)); fi
}
check "1 lb ground beef is 453.6 g" .beef 453.6
check "an ounce of a liquid is flagged" '.milk_oz | test("check")' true
check "1 cup flour is USDA's cup" .flour 125
check "1 tbsp butter is USDA's tbsp" .butter 14.2
check "2 large eggs are two USDA large" .eggs 100
check "2 eggs with no size are two medium" .eggs_plain 88
check "3 cloves garlic are 9 g" .garlic 9
check "a pint is Mealie's 2 cups" .pint 250
check "USDA's \"cup pieces\" is a cup" .mango 165
check "salt to taste has no quantity" .salt '"no quantity"'
check "1 can of a food with no can size is a gap" .can null
check "a person's grams_each counts a can" .can_each 425
check "Mealie's fields, rounded" '.fields | [.calories, .proteinContent, .cholesterolContent, .sodiumContent]' '["402","25","70","613"]'
check "unsaturated is mono plus poly" .fields.unsaturatedFatContent '"8.5"'
check "imported text is read as numbers" '[.compared[] | .old]' '[350,20,null,1000,500]'
check "only more than 25% apart is marked" '[.compared[] | .off]' '[false,true,false,true,false]'
check "frying oil: said so, or a cup or more in a recipe that fries, two in any" .frying '[true,true,false,false,true]'
check "the macro tag" .tag '"macros fiber 4 protein 25 fat 15.3 carbs 30.6 sugar 4 water 82%"'
check "the Mealie userscript draws that tag" .drawn true

# Self-check canary: TEST_SELFCHECK=1 forces one failure so this suite's own
# failure path is exercised.
[[ "${TEST_SELFCHECK:-}" == 1 ]] && { echo "  FAIL  selfcheck canary (deliberate failure)"; FAIL=$((FAIL + 1)); }

echo ""
echo "  ${PASS} passed, ${FAIL} failed"
[ "$FAIL" -eq 0 ]
