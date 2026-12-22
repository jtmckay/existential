---
name: recipe_image
x-exist-project: automation
needs:
  - mealie
  - agent
  - comfy
machine:
  description: A new image for each Mealie recipe tagged "new image", and one for each recipe without one.
  initial: fill
  states:
    fill:
      invoke: fill
      transitions: {done: done}
      emits: [comfy, notify]
    done: {final: true}
    failed: {final: true}
cron:
  recipe-image.md: |
    ---
    cron: "17 * * * *"
    machine: recipe_image
    ---

    Hourly: a new image for each Mealie recipe tagged "new image", and one for each without one.
scripts:
  fill.sh: |
    #!/usr/bin/env bash
    # recipe_image's fill: a new image for each Mealie recipe tagged "new image" (the
    # Mealie userscript's button on a recipe page), and one for each recipe with none.
    # Claude finds a photo on the web (lib/agent.sh), never one turned down before; when
    # Claude is not signed in, or finds none, ComfyUI makes one (the comfy machine,
    # which waits its turn for the GPU), and a later run puts it in Mealie. The tag
    # comes off once the new image is in. Hourly, or now:
    #
    #   docker exec automation decree emit --machine recipe_image </dev/null
    #
    # In its state/ (the store): sources.tsv, each recipe's image and where it came
    # from; rejected.tsv, the ones turned down; pending.tsv, the comfy runs not in yet.
    set -euo pipefail
    source ".decree/lib/mealie.sh"
    source ".decree/lib/agent.sh"
    mealie_ready

    TAG="new image"
    dir="${DECREE_STATE_DIR:-.decree/machines/recipe_image/state}"
    mkdir -p "$dir"
    touch "$dir/sources.tsv" "$dir/rejected.tsv" "$dir/pending.tsv"
    put=()  # "slug<TAB>name" of each recipe given an image this run

    # upload <slug> <file> <source>: the image into Mealie, the tag off, where it came from kept.
    upload() {
        local sig mime ext recipe
        sig="$(head -c 12 "$2" | od -An -tx1 | tr -d ' \n')"  # its first bytes say what it is
        case "$sig" in
        ffd8ff*) mime=image/jpeg ext=jpg ;;
        89504e47*) mime=image/png ext=png ;;
        52494646????????57454250) mime=image/webp ext=webp ;;
        *) return 1 ;;
        esac
        curl -fsS --max-time 120 -X PUT "${MEALIE_URL%/}/api/recipes/$1/image" \
            -H "Authorization: Bearer ${MEALIE_API_TOKEN}" -F "image=@$2;type=${mime}" -F "extension=${ext}" >/dev/null || return 1
        recipe="$(mealie GET "/recipes/$1")"
        if jq -e --arg t "$TAG" 'any(.tags[]?; .name == $t)' <<<"$recipe" >/dev/null; then
            mealie PATCH "/recipes/$1" "$(jq -c --arg t "$TAG" '{tags: [.tags[] | select(.name != $t)]}' <<<"$recipe")" >/dev/null
        fi
        { awk -F'\t' -v s="$1" '$1 != s' "$dir/sources.tsv"; printf '%s\t%s\n' "$1" "$3"; } > "$dir/sources.tsv.tmp"
        mv "$dir/sources.tsv.tmp" "$dir/sources.tsv"
        put+=("$1"$'\t'"$(jq -r .name <<<"$recipe")")
        echo "fill: $1: new image from $3"
    }

    # The comfy runs asked for before: each done one goes in, a failed one is asked again
    # below, and one with no word after a day is let go.
    : > "$dir/pending.tsv.tmp"
    while IFS=$'\t' read -r slug id; do
        [ -n "$slug" ] || continue
        st=".decree/machines/comfy/state/status/runs/${id}.json"
        state="$(jq -r '.state // empty' "$st" 2>/dev/null || true)"
        # decree's own word on the run beats a status file a failed run never updated.
        [ "$state" = "done" ] || [ "$(jq -r 'select(.type == "run_finished") | .state' ".decree/runs/${id}/events.jsonl" 2>/dev/null)" != failed ] || state=failed
        case "$state" in
        done)
            path="$(jq -r '[.files[]?.path // empty][0] // empty' "$st")"
            if [ -n "$path" ] && [ -s "$path" ] && upload "$slug" "$path" "comfy:${path##*/}"; then continue; fi
            echo "fill: $slug: comfy run $id gave no image Mealie took" ;;
        failed) echo "fill: $slug: comfy run $id failed: $(jq -r '.error // "?"' "$st")" ;;
        *)
            when="$(sed -E 's/^([0-9]{4})([0-9]{2})([0-9]{2})T([0-9]{2})([0-9]{2})([0-9]{2}).*/\1-\2-\3T\4:\5:\6Z/' <<<"$id")"
            if [ "$(( $(date +%s) - $(date -d "$when" +%s 2>/dev/null || date +%s) ))" -lt 86400 ]; then
                printf '%s\t%s\n' "$slug" "$id" >> "$dir/pending.tsv.tmp"
            else
                echo "fill: $slug: comfy run $id not done after a day; asking again"
            fi ;;
        esac
    done < "$dir/pending.tsv"
    mv "$dir/pending.tsv.tmp" "$dir/pending.tsv"

    # What wants an image: tagged, or without one; not those a comfy run is making.
    todo="$(mealie GET '/recipes?perPage=-1' | jq -c --arg t "$TAG" '.items[]
        | select((.image // "") == "" or any(.tags[]?; .name == $t))
        | {slug, name, tagged: any(.tags[]?; .name == $t)}' | grep -vFf <(cut -f1 "$dir/pending.tsv" | sed 's/.*/"slug":"&"/; /^"slug":""$/d') || true)"

    claude=1
    agent_ready || { claude=0; echo "fill: Claude is not signed in: ComfyUI makes each image"; }
    while IFS= read -r r; do
        [ -n "$r" ] || continue
        slug="$(jq -r .slug <<<"$r")"
        recipe="$(mealie GET "/recipes/${slug}")" || continue
        name="$(jq -r .name <<<"$recipe")"
        about="$(jq -r '[.description // "", (.recipeIngredient // [] | map(.note // .display // "") | join(", "))] | join(" — ")' <<<"$recipe" | head -c 600)"
        # A tagged recipe's image is turned down: neither it nor its page is picked again.
        if [ "$(jq -r .tagged <<<"$r")" = true ]; then
            src="$(awk -F'\t' -v s="$slug" '$1 == s {print $2}' "$dir/sources.tsv")"
            [ -z "$src" ] || grep -qxF "${slug}"$'\t'"${src}" "$dir/rejected.tsv" || printf '%s\t%s\n' "$slug" "$src" >> "$dir/rejected.tsv"
        fi
        if [ "$claude" = 1 ]; then
            not="$(awk -F'\t' -v s="$slug" '$1 == s && $2 ~ /^https?:/ {print "- " $2}' "$dir/rejected.tsv")"
            out="$(agent "Find a photo of this dish on the web, to show on its recipe in a home recipe app. The dish: ${name}. About it: ${about}
    Search the web, and pick a photo of the finished dish that looks like this recipe (not a person, logo, step or ingredient shot), with no words on it: no title, caption, watermark or site name.${not:+ These were turned down; pick none of them, nor another photo from the same pages:
    ${not}}
    Reply with only the image file's direct https URL on one line, nothing else. If you find none, reply NONE." </dev/null 2>&1)" || {
                claude=0; echo "fill: Claude could not answer, so ComfyUI makes the rest: $(tail -n 1 <<<"$out")"; }
            # A usage limit too far off leaves STOP: this run goes on without Claude.
            if [ -n "${DECREE_ROOT_RUN_DIR:-}" ] && [ -f "$DECREE_ROOT_RUN_DIR/STOP" ]; then
                rm -f "$DECREE_ROOT_RUN_DIR/STOP"; claude=0; echo "fill: Claude's usage limit: ComfyUI makes the rest"
            fi
            url=""
            [ "$claude" = 0 ] || url="$(grep -oE 'https://[^ )>"]+' <<<"$out" | head -1 || true)"
            if [ -n "$url" ] && ! grep -qxF "${slug}"$'\t'"${url}" "$dir/rejected.tsv"; then
                f="$(mktemp)"
                if curl -fsSL --max-time 30 --max-filesize 20000000 -A 'Mozilla/5.0' -o "$f" "$url" && upload "$slug" "$f" "$url"; then
                    rm -f "$f"; continue
                fi
                rm -f "$f"
                echo "fill: $slug: Claude's pick ($url) did not download as an image"
            fi
        fi
        # ComfyUI makes one; the run that finds it done puts it in. FLUX draws what the
        # prompt names, so it gets the dish and its foods, never a blog title, a
        # description or the word "text": given those, it letters them on the photo.
        dish="$(sed -E 's/[[:space:]]*(:|[[:space:]]-[[:space:]]|–|—|\|).*$//; s/\([^)]*\)//g;
            s/\b([Rr]ecipes?|[Cc]opycat|[Ee]asy|[Bb]est|[Hh]omemade|[Pp]erfect)\b//g;
            s/[[:space:]]+/ /g; s/^ //; s/ $//; s/^(for|of) //' <<<"$name")"
        foods="$(jq -r '[.recipeIngredient[]?.food.name // empty] | unique | .[:8] | join(", ")' <<<"$recipe")"
        id="$(printf 'An appetizing close-up food photograph of %s%s, the finished dish, served on a plate on a home kitchen table, natural light, three-quarter view. A clean, unbranded photo of only the food, the plate and the table.\n' \
            "${dish:-$name}" "${foods:+, made with ${foods}}" |
            decree emit --machine comfy --param type=image-text --param width=1024 --param height=768 \
                --param output_prefix="recipe-image/${slug}")"
        printf '%s\t%s\n' "$slug" "$id" >> "$dir/pending.tsv"
        echo "fill: $slug: ComfyUI is making one (comfy run $id)"
    done <<<"$todo"

    # One notice for what went in.
    [ "${#put[@]}" -gt 0 ] || exit 0
    click=""
    [ "${#put[@]}" -ne 1 ] || click="$(mealie_link "${put[0]%%$'\t'*}")"
    printf '%s\n' "${put[@]#*$'\t'}" | decree emit --machine notify --param ntfy_topic=decree \
        --param ntfy_title="New recipe images: ${#put[@]}" ${click:+--param ntfy_click="$click"} \
        --param ntfy_tags=frame_with_picture >/dev/null
---
# recipe_image

A new image for each Mealie recipe tagged "new image" (the Mealie userscript's *New image*
button on a recipe page), and one for each recipe without an image, hourly. Claude finds a photo
on the web, never one turned down before; without Claude, or when it finds none, ComfyUI makes
one, which goes in on a later run. The tag comes off once the new image is in.
