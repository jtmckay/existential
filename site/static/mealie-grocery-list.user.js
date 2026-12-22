// ==UserScript==
// @name         Send the grocery list from Mealie
// @namespace    https://existential.company
// @version      1.6.0
// @description  Mealie, with the stack's buttons: send the week's grocery list from the meal planner; find a recipe from the recipe list; ask for a recipe's new image; each recipe's macros as a bar.
// @include      https://mealie.*/*
// @grant        GM_xmlhttpRequest
// @grant        GM_getValue
// @grant        GM_setValue
// @connect      *
// @run-at       document-idle
// @downloadURL  https://existential.company/mealie-grocery-list.user.js
// @updateURL    https://existential.company/mealie-grocery-list.user.js
// ==/UserScript==

// Two buttons on Mealie (mealie.<domain>), each running one of the stack's machines
// through the automation API (automation.<domain>), as its Run page does:
//   - the meal planner: Send grocery list, which runs grocery_list;
//   - the recipe list: a magnifying glass that opens into a box; what you type there
//     goes to recipe_find, and a tap anywhere else closes and clears it;
// and on every recipe card and recipe page, its macros as a colored bar (below). On a recipe
// page, New image tags the recipe "new image" in Mealie (as you, with your login; tap again to
// take it back): the recipe_image machine finds or makes a new one within the hour.
// Mealie at another address: add it to this script's User includes in Tampermonkey,
// and the first tap asks for the automation address. It asks once for
// AUTOMATION_API_SECRET and keeps both in Tampermonkey; a refused secret is
// forgotten and asked for again. It talks to nothing but that one address.
(() => {
    const guess = location.hostname.startsWith('mealie.') ? location.origin.replace('://mealie.', '://automation.') : '';
    const BLUE = '#027bcb';
    const el = (tag, css, text) => {
        const e = document.createElement(tag);
        e.style.cssText = 'box-sizing:border-box;margin:0;font-family:sans-serif;' + css;
        if (text) e.textContent = text;
        return e;
    };
    const floating = 'position:fixed;left:12px;bottom:12px;z-index:2147483647;display:none;';
    const ring = `border:2px solid ${BLUE};background:#000;color:#fff;box-shadow:0 2px 8px rgba(0,0,0,.3);`;

    // An address is https://host (https:// may be left off); anything else is asked again.
    const address = (a) => {
        a = (a || '').trim().replace(/\/+$/, '');
        if (!/^https?:\/\//.test(a)) a = 'https://' + a;
        return /^https?:\/\/[^/\s]+\.[^/\s]+$/.test(a) ? a : '';
    };
    // send(path, body, done): POST to the automation API; done(ok, text) says how it went.
    const send = (path, body, done) => {
        let api = address(GM_getValue('api', guess));
        if (!api) api = address(prompt('Address of the automation API (not the secret), e.g. https://automation.<your domain>'));
        if (!api) { done(false, 'That is not an address'); return; }
        GM_setValue('api', api);
        let key = GM_getValue('secret', '');
        if (!key) key = (prompt('The secret: AUTOMATION_API_SECRET, in services/automation/.env') || '').trim();
        if (!key) { done(false, ''); return; }
        GM_setValue('secret', key);  // kept until the API refuses it
        GM_xmlhttpRequest({
            method: 'POST', url: api + path, data: body,
            headers: { authorization: 'Bearer ' + key, 'idempotency-key': crypto.randomUUID(),
                'content-type': 'text/plain; charset=utf-8' },
            onload: (r) => {
                if (r.status === 401 || r.status === 403) { GM_setValue('secret', ''); done(false, 'Secret refused'); return; }
                if (r.status === 404 || r.status === 405) { GM_setValue('api', ''); done(false, 'Not the automation API: tap to set it again'); return; }
                if (r.status >= 300) { done(false, `Failed (${r.status})`); return; }
                done(true, '');
            },
            // No answer is likely away from home (the API is not public): keep the address.
            onerror: (r) => done(false, 'No answer from ' + api.replace(/^https?:\/\//, '') + (r && r.error ? ': ' + r.error : '')),
        });
    };

    // The meal planner: Send grocery list.
    const grocery = el('button', floating + ring + 'min-height:48px;padding:12px 20px;border-radius:24px;font-weight:600;font-size:16px');
    const say = (text, ms) => {
        grocery.textContent = text;
        if (ms) setTimeout(() => { grocery.textContent = 'Send grocery list'; grocery.disabled = false; }, ms);
    };
    say('Send grocery list');
    grocery.addEventListener('click', () => {
        grocery.disabled = true;
        say('Sending…');
        send('/grocery-list', '', (ok, text) => (ok ? say('Sent ✓ — check your phone', 4000) : say(text || 'Send grocery list', text ? 8000 : 1)));
    });

    // The recipe list: a magnifying glass that opens into a box for recipe_find.
    const find = el('div', floating + ring + 'align-items:center;gap:8px;height:56px;min-width:56px;border-radius:28px;padding:0 6px');
    const glass = el('button', 'flex:none;display:flex;align-items:center;justify-content:center;width:40px;height:40px;' +
        'padding:0;border:0;border-radius:20px;background:transparent;color:#fff');
    glass.innerHTML = '<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" ' +
        'stroke-linecap="round"><circle cx="10.5" cy="10.5" r="6.5"/><line x1="15.5" y1="15.5" x2="21" y2="21"/></svg>';
    const input = el('input', 'display:none;flex:1;min-width:0;height:40px;padding:0 8px;border:0;border-radius:6px;' +
        'background:#fff;color:#000;font-size:16px');
    input.placeholder = 'A recipe for…';
    input.enterKeyHint = 'send';
    const go = el('button', `display:none;flex:none;height:40px;padding:0 14px;border:0;border-radius:6px;background:${BLUE};` +
        'color:#fff;font-weight:600;font-size:15px', 'Find');
    const note = el('div', 'position:fixed;left:12px;right:12px;bottom:80px;z-index:2147483647;display:none;padding:10px 14px;' +
        'border-radius:8px;background:#000;color:#fff;font-size:14px;box-shadow:0 2px 8px rgba(0,0,0,.3)');
    find.append(glass, input, go);
    let open = false;
    const shut = () => {
        open = false;
        input.value = '';
        input.style.display = go.style.display = 'none';
        find.style.right = 'auto';
        input.blur();
    };
    const show = (text) => {
        note.textContent = text;
        note.style.display = 'block';
        setTimeout(() => { note.style.display = 'none'; }, 5000);
    };
    glass.addEventListener('click', () => {
        if (open) return;
        open = true;
        input.style.display = 'block';
        go.style.display = 'block';
        find.style.right = '12px';
        input.focus();
    });
    const ask = () => {
        const want = input.value.trim();
        if (!want) return;
        go.disabled = true;
        go.textContent = '…';
        send('/recipe-find', want, (ok, text) => {
            go.disabled = false;
            go.textContent = 'Find';
            if (!ok) { if (text) show(text); return; }
            shut();
            show(`Looking for “${want}”: the recipe comes to your phone, and into Mealie.`);
        });
    };
    go.addEventListener('click', ask);
    input.addEventListener('keydown', (e) => { if (e.key === 'Enter') ask(); });
    // A tap anywhere else closes the box and clears it.
    document.addEventListener('pointerdown', (e) => { if (open && !find.contains(e.target)) shut(); }, true);

    // A recipe page: New image, the tag "new image" on or off.
    const TAG = 'new image';
    const redo = el('button', floating + ring + 'min-height:48px;padding:12px 20px;border-radius:24px;font-weight:600;font-size:16px', 'New image');
    let redoSlug = '', tagged = false;
    const api = (method, path, body) => fetch('/api' + path, { method, credentials: 'same-origin',
        headers: body ? { 'content-type': 'application/json' } : {}, body: body && JSON.stringify(body) })
        .then((r) => (r.ok ? r.json() : Promise.reject(new Error(`Mealie said ${r.status}`))));
    const redoSay = () => { redo.textContent = tagged ? 'Undo new image' : 'New image'; };
    redo.addEventListener('click', () => {
        const slug = redoSlug;
        redo.disabled = true;
        redo.textContent = '…';
        api('GET', '/organizers/tags?perPage=-1')
            .then((t) => t.items.find((x) => x.name === TAG) || api('POST', '/organizers/tags', { name: TAG }))
            .then((tag) => api('GET', '/recipes/' + slug).then((r) => {
                const others = (r.tags || []).filter((x) => x.name !== TAG);
                return api('PATCH', '/recipes/' + slug, { tags: tagged ? others : [...others, { id: tag.id, name: tag.name, slug: tag.slug }] });
            }))
            .then((r) => {
                tagged = (r.tags || []).some((x) => x.name === TAG);
                if (tagged) show('A new image comes within the hour; this one is not picked again.');
            })
            .catch((e) => show('Could not change the tag: ' + e.message))
            .finally(() => { redo.disabled = false; redoSay(); });
    });

    document.body.append(grocery, find, redo, note);

    // Mealie changes pages without loading one, so the buttons follow the address.
    const recipes = /^\/g\/[^/]+(\/recipes(\/.*)?)?\/?$/;
    setInterval(() => {
        grocery.style.display = location.pathname.includes('/mealplan') ? 'block' : 'none';
        const here = recipes.test(location.pathname);
        find.style.display = here ? 'flex' : 'none';
        if (!here && open) shut();
        const slug = /^\/g\/[^/]+\/r\/([^/?#]+)\/?$/.exec(location.pathname)?.[1] || '';
        redo.style.display = slug && !location.search.includes('edit') ? 'block' : 'none';
        if (slug && slug !== redoSlug) {
            redoSlug = slug;
            tagged = false;
            redoSay();
            api('GET', '/recipes/' + slug).then((r) => { if (redoSlug === slug) { tagged = (r.tags || []).some((x) => x.name === TAG); redoSay(); } }).catch(() => {});
        }
    }, 500);

    // Each recipe's macro tag, which nutrition writes ("macros fiber 4.1 protein 1.6 fat 3.3
    // carbs 24.3 sugar 17.9 water 82%"), is drawn as a bar, always first among its tags, on
    // the recipe cards and the recipe page: grams a serving, left to right, fiber (green),
    // protein (blue), fat (white), the rest of the carbs (tan) and sugar (red); the thin
    // light blue line under it is how much of the serving is water. The numbers are its tooltip.
    // Mealie's tag order is its own, a card shows only two tags, and a phone shortens them, so
    // the script reads every recipe's tags from Mealie (as you, with your login), once a page
    // and again when it meets a recipe it has not seen, and hides the tag wherever it shows.
    const MACROS = /^macros fiber ([\d.]+) protein ([\d.]+) fat ([\d.]+) carbs ([\d.]+) sugar ([\d.]+) water (\d+)%$/;
    const COLORS = ['#43a047', '#1e88e5', '#ffffff', '#d2b48c', '#e53935'];
    const bar = (name, small) => {
        const [fiber, protein, fat, carbs, sugar, water] = name.match(MACROS).slice(1).map(Number);
        const grams = [fiber, protein, fat, Math.max(0, carbs - sugar - fiber), sugar];
        const all = grams.reduce((a, b) => a + b, 0) || 1;
        const b = el('span', `display:inline-flex;flex-direction:column;vertical-align:middle;margin:4px 4px 0 0;flex:none;` +
            `width:${small ? 100 : 160}px;height:${small ? 24 : 32}px;border:1px solid rgba(0,0,0,.35);border-radius:4px;overflow:hidden;background:#fff`);
        const top = el('span', 'display:flex;flex:1');
        grams.forEach((g, i) => { if (g > 0) top.append(el('span', `width:${100 * g / all}%;background:${COLORS[i]}`)); });
        const under = el('span', `height:${small ? 4 : 5}px;background:#eceff1;border-top:1px solid rgba(0,0,0,.2)`);
        under.append(el('span', `display:block;height:100%;width:${Math.min(100, water)}%;background:#81d4fa`));
        b.append(top, under);
        b.title = `A serving: fiber ${fiber} g, protein ${protein} g, fat ${fat} g, carbs ${carbs} g (sugar ${sugar} g); ${water}% water`;
        b.dataset.macros = name;
        return b;
    };
    let macros = new Map(), asking = false, askedAt = 0, askedPage = '';  // recipe slug → its macro tag
    const askMealie = () => {
        if (asking || Date.now() - askedAt < 10000) return;
        asking = true;
        askedAt = Date.now();
        fetch('/api/recipes?perPage=-1', { credentials: 'same-origin' }).then((r) => (r.ok ? r.json() : null)).then((r) => {
            if (r) macros = new Map(r.items.map((x) => [x.slug, (x.tags || []).map((t) => t.name).find((n) => MACROS.test(n)) || '']));
        }).catch(() => {}).finally(() => { asking = false; });
    };
    const slugIn = (href) => (href || '').split('/r/')[1]?.split(/[/?#]/)[0] || '';
    setInterval(() => {
        if (askedPage !== location.pathname) { askedPage = location.pathname; askedAt = 0; askMealie(); }
        // A tag that now shows another (Mealie redraws as you move around) is shown again.
        for (const chip of document.querySelectorAll('[data-macros-hidden]')) {
            if (chip.textContent.trim().startsWith('macros ')) continue;
            chip.style.display = '';
            delete chip.dataset.macrosHidden;
        }
        // Each recipe's tags: its card's, or the recipe page's own; the bar goes first among them.
        const page = slugIn(location.pathname);
        const groups = [...document.querySelectorAll('a.v-card[href*="/r/"]')].map((card) => [slugIn(card.getAttribute('href')), card]);
        if (page) groups.push([page, null]);
        for (const [slug, card] of groups) {
            const chips = [...(card || document).querySelectorAll('.v-chip')].filter((c) => card || !c.closest('a.v-card'));
            const box = (chips.find((c) => c.textContent.trim().startsWith('macros ')) || chips[0])?.parentElement;
            const old = box?.querySelector(':scope > [data-macros]');
            for (const c of chips) if (c.textContent.trim().startsWith('macros ')) { c.style.display = 'none'; c.dataset.macrosHidden = ''; }
            if (!box) continue;
            if (!macros.has(slug)) { askMealie(); continue; }
            const name = macros.get(slug);
            if (old && old.dataset.macros === name && box.firstElementChild === old) continue;
            old?.remove();
            if (name) box.prepend(bar(name, !!card));
        }
    }, 500);
})();
