---
name: learn
x-exist-project: automation
needs:
  - firecrawl
  - model
  - notify
machine:
  description: A syllabus for learning what the message names, from what the web has on it (docs, tutorials, videos), with a hands-on guide written where nothing found teaches a step; to workspace/ai/learn/<subject>/.
  data:
    workspace: {type: string, default: /workspace}
    ntfy_topic: {type: string, default: digest}
    # Guides written at most: each is one more long model call.
    guides: {type: int, default: 3}
  initial: learn
  states:
    learn:
      invoke:
        script: {name: learn, timeout: 90m}
      transitions: {done: done}
      emits: [notify]
    done: {final: true}
    failed: {final: true}
x-exist-endpoints:
  # The body is what you want to learn, and anything about you that helps:
  # "planning domain definition language; I know Python".
  - path: /learn
    mcp: true
    body: required
    message:
      machine: learn
scripts:
  learn.sh: |
    #!/usr/bin/env bash
    # learn: a syllabus for the message body ("planning domain definition language; I
    # know Python"). The web is searched from several angles (docs, tutorials, videos,
    # courses); the chat model orders what it found into modules, each with its links,
    # and names the modules nothing found teaches hands-on. For each of those (at most
    # `guides`) it writes a guide: one Markdown file of small steps, each one snippet to
    # copy, then what it did. A link in the syllabus is always one the search found.
    #
    # Writes ai/learn/<subject>/syllabus.md and its guides, NN-<module>.md, beside it; a
    # second run on the same topic replaces them.
    #
    #   docker exec -i automation decree emit --machine learn <<<'planning domain definition language'
    set -euo pipefail
    source ".decree/lib/firecrawl.sh"
    source ".decree/lib/model.sh"
    firecrawl_on || { echo "learn: Firecrawl is off, and the syllabus is built from what it finds (EXIST_IS_AI_FIRECRAWL=true)" >&2; exit 1; }
    model_ready || { echo "learn: no model to write the syllabus (EXIST_MODEL_URL)" >&2; exit 1; }
    export MODEL_TIMEOUT="${MODEL_TIMEOUT:-600}"

    want="$(awk 'NR==1 && /^---$/{s=1; next} s && /^---$/{s=0; next} !s' "$DECREE_MESSAGE" | sed '/./,$!d')"
    [ -n "${want//[[:space:]]/}" ] || { echo "learn: the message body names what to learn, e.g. planning domain definition language" >&2; exit 1; }
    topic="$(head -n 1 <<<"$want" | sed 's/[;:,(].*//; s/[[:space:]]*$//')"
    slug="$(printf '%s' "$topic" | tr 'A-Z' 'a-z' | tr -cs 'a-z0-9' '-' | sed 's/^-*//; s/-*$//' | cut -c1-60)"
    [ -n "$slug" ] || slug="topic"
    out="${DECREE_DATA_WORKSPACE}/ai/learn/${slug}"
    run="$DECREE_RUN_DIR"

    # ── what the web has ──────────────────────────────────────────────────────────
    # Short pages here: 25 of them fit the model's context beside the instructions.
    : >"${run}/search.md"
    for q in "${topic} official documentation" "${topic} tutorial for beginners" \
        "${topic} guide with examples" "${topic} site:youtube.com" "${topic} course lecture"; do
        WEB_PAGE_CHARS=1500 web_search "$q" 5 >>"${run}/search.md" || echo "learn: no results for: ${q}"
    done
    # A page two searches found goes to the model once.
    awk '/^<source url="/ { keep = !seen[$0]++ } keep' "${run}/search.md" >"${run}/sources.md"
    # url<TAB>title of each page found, once.
    awk '/^<source url="/ { u = $0; sub(/^<source url="/, "", u); sub(/">$/, "", u); getline; sub(/^# /, ""); if (!seen[u]++) print u "\t" $0 }' \
        "${run}/sources.md" >"${run}/found.tsv"
    found="$(wc -l <"${run}/found.tsv")"
    [ "$found" -gt 0 ] || { echo "learn: the search found nothing for: ${topic}" >&2; exit 1; }
    echo "learn: ${found} pages found for ${topic}"

    # ── the syllabus ──────────────────────────────────────────────────────────────
    system="You plan how one person learns a subject, from web pages a search found.
    Reply with one JSON object and no other text:
    {\"title\": \"the subject, properly named\",
     \"overview\": \"two or three sentences: what it is and what they will be able to do at the end\",
     \"prerequisites\": [\"what to know first, short\"],
     \"modules\": [{\"title\": \"short\", \"goal\": \"what they can do after it, one sentence\",
       \"topics\": [\"the ideas it covers, short\"],
       \"resources\": [{\"url\": \"a URL from the pages given\", \"note\": \"what to read or watch there, and why\"}],
       \"guide\": \"empty, or one sentence: the hands-on example a guide should walk through, when no page given teaches this module by doing; built on the tech the learner says they use, when they name any\"}],
     \"project\": \"one exercise at the end that uses every module\"}
    Four to eight modules, from first contact to real use, each building on the one before.
    Every url must be one of the pages given, copied exactly; never invent one, and leave out a page that is off the subject, a forum question or an advertisement.
    Prefer official documentation, a well-known tutorial and a good video for each module.
    Ask for a guide only where doing it teaches more than reading, and the pages given do not already walk through it step by step."
    reply="$(model_chat "$system" "What I want to learn: ${want}

    $(cat "${run}/sources.md")")" || { echo "learn: no answer from the model" >&2; exit 1; }
    # The links kept are the ones found: whatever else the model wrote is dropped.
    jq -R -s -r 'split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: (.[1] // .[0])}) | from_entries' \
        "${run}/found.tsv" >"${run}/found.json"
    if ! printf '%s' "$reply" | sed '/^```/d' | jq -e --slurpfile found "${run}/found.json" '
        select(type == "object" and (.modules | type) == "array" and (.modules | length) > 0) |
        .modules |= map(.resources = [(.resources // [])[] | select((.url | type) == "string" and $found[0][.url] != null)
            | .title = $found[0][.url]] | .guide = ((.guide // "") | tostring))' >"${run}/plan.json" 2>/dev/null; then
        echo "learn: the model's answer was not a syllabus:" >&2
        head -c 2000 <<<"$reply" >&2
        exit 1
    fi
    rm -rf "${out:?}.new"
    mkdir -p "${out}.new"

    # ── the guides ────────────────────────────────────────────────────────────────
    guide_system="You write a hands-on guide: one Markdown file a person follows at their keyboard to learn by doing.
    - Start with a # title, one paragraph on what they will build and why it teaches the subject, and what to install.
    - For the subject's own tools, install only what the pages given show how to install, with their commands; for a tool they do not, name it and link the page given that names it. Never invent a package name or command for them. Prefer a tool that runs in the browser when a page given shows one.
    - Where the learner names tech they use (a language, a database, a message bus), build the example on it, through its official client library, installed the usual way (pip, npm, go get); never reimplement its protocol. Assume the tech itself is installed and running.
    - The guide stands on its own: never refer to an earlier guide, module or project they have not been shown.
    - Then numbered steps, each a ## Step N heading. A step is one small idea: a sentence or two on why, then ONE short code block (at most about fifteen lines) with its language, saying above it which file it goes in and whether to create the file, add to the end of it, or replace a named part.
    - After the block, a short What just happened paragraph, then how to run or check it and what they should see.
    - Build one working example a little at a time. Never show the whole program in one block; the last step runs the finished example and suggests two changes to try.
    - Use the syntax the pages given show. Where they disagree or say nothing, use the subject's standard, well-known form.
    - End with ## Read more: the pages given that helped, as Markdown links.
    Reply with the Markdown only."
    n=0
    max="${DECREE_DATA_GUIDES:-3}"
    : >"${run}/guides.tsv"
    while IFS=$'\t' read -r i title ask; do
        [ "$n" -lt "$max" ] || { echo "learn: guide for ${title} left out (guides=${max})"; continue; }
        context=""
        while read -r url; do
            case "$url" in *youtube.com/*|*youtu.be/*|*vimeo.com/*) continue ;; esac
            page="$(web_read "$url" 2>/dev/null)" || continue
            page="${page:0:8000}"
            [ -n "$page" ] && context+="<source url=\"${url}\">
    ${page}
    </source>
    "
        done < <(jq -r --argjson i "$i" '.modules[$i].resources[].url' "${run}/plan.json" | head -n 2)
        name="$(printf '%02d-%s.md' $((i + 1)) "$(printf '%s' "$title" | tr 'A-Z' 'a-z' | tr -cs 'a-z0-9' '-' | sed 's/^-*//; s/-*$//' | cut -c1-50)")"
        # A guide is a long answer: twenty minutes, where the plan has ten.
        if guide="$(MODEL_TIMEOUT=1200 model_chat "$guide_system" "Subject: ${topic}
    The learner: ${want}
    This module: ${title}
    The example to walk through: ${ask}

    ${context:-No pages for this module.}")" && [ -n "${guide//[[:space:]]/}" ]; then
            # Some models wrap the whole answer in one fence: only that outer one is taken off.
            awk 'NR == 1 && /^```/ { wrapped = 1; next } { line[++k] = $0 } END { if (wrapped && line[k] ~ /^```[[:space:]]*$/) k--; for (j = 1; j <= k; j++) print line[j] }' \
                <<<"$guide" >"${out}.new/${name}"
            heading="$(sed -n 's/^# //p' "${out}.new/${name}" | head -n 1)"
            printf '%s\t%s\t%s\n' "$i" "$name" "${heading:-$title}" >>"${run}/guides.tsv"
            n=$((n + 1))
            echo "learn: wrote ${name}"
        else
            echo "learn: no guide for ${title}: the model did not answer"
        fi
    done < <(jq -r '.modules | to_entries[] | select(.value.guide != "") | "\(.key)\t\(.value.title | gsub("[\t\n]"; " "))\t\(.value.guide | gsub("[\t\n]"; " "))"' "${run}/plan.json")

    # ── syllabus.md ───────────────────────────────────────────────────────────────
    jq -R -s 'split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: {name: .[1], title: .[2]}}) | from_entries' \
        "${run}/guides.tsv" >"${run}/guides.json"
    jq -r --slurpfile guides "${run}/guides.json" --arg want "$want" --arg date "$(date +%F)" '
        def kind: if test("youtube\\.com/|youtu\\.be/|vimeo\\.com/") then "Video" else "Read" end;
        def md: gsub("(?<c>[\\[\\]])"; "\\\(.c)");
        "# Learn: \(.title)\n",
        "Asked for: \($want | gsub("\n"; " "))  \nBuilt \($date) from a web search. Every link below is a page it found; a guide is written by the model from those pages, so check a step against the docs when it does not work.\n",
        (.overview // ""), "",
        (if (.prerequisites // []) | length > 0 then "## Before you start\n", ((.prerequisites[]) | "- \(.)"), "" else empty end),
        (.modules | to_entries[] |
            "## \(.key + 1). \(.value.title)\n",
            "\(.value.goal // "")\n",
            (if (.value.topics // []) | length > 0 then "Covers: \(.value.topics | join(", ")).\n" else empty end),
            ((.value.resources[] | "- \(.url | kind): [\(.title | md)](\(.url)): \(.note // "")")),
            ($guides[0][.key | tostring] // empty | "- Guide: [\(.title | md)](./\(.name))"),
            ""),
        (if (.project // "") != "" then "## Put it together\n", .project, "" else empty end)
    ' "${run}/plan.json" >"${out}.new/syllabus.md"

    rm -rf "$out"
    mv "${out}.new" "$out"
    title="$(jq -r .title "${run}/plan.json")"
    modules="$(jq '.modules | length' "${run}/plan.json")"
    echo "learn: ai/learn/${slug}/syllabus.md, ${modules} modules, ${n} guides"
    printf '%s modules, %s guides.\nworkspace/ai/learn/%s/syllabus.md\n' "$modules" "$n" "$slug" |
        decree emit --machine notify --param ntfy_topic="$DECREE_DATA_NTFY_TOPIC" \
            --param ntfy_title="Syllabus: ${title}" --param ntfy_tags=books >/dev/null
---
# learn

A syllabus for learning what the message names, from what the web has on it (docs,
tutorials, videos), with a hands-on guide written where nothing found teaches a step; to
workspace/ai/learn/<subject>/syllabus.md and its guides beside it, with a pointer on ntfy's
`digest` topic.

```bash
curl -X POST https://automation.<domain>/learn -H "Authorization: Bearer $AUTOMATION_API_SECRET" \
  --data-binary 'planning domain definition language; I know Python'
```
