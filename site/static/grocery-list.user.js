// ==UserScript==
// @name         Grocery list for Target
// @namespace    https://existential.company
// @version      1.4.1
// @description  Walks a grocery list on target.com: each time the cart grows, the next item's search opens.
// @match        https://www.target.com/*
// @grant        none
// @run-at       document-idle
// @downloadURL  https://existential.company/grocery-list.user.js
// @updateURL    https://existential.company/grocery-list.user.js
// ==/UserScript==

// The list comes in the link, after the #:
//   https://www.target.com/s?searchTerm=eggs#exist-list=eggs|milk~Dairy~0|sour cream (2 cups)&exist-recipes=Tacos
// Items are split by |; an item may add ~<aisle>~<recipe numbers>, which count from
// 0 in exist-recipes. Each is searched for without what is in brackets.
//
// The tab the link opens walks the list: a bar along the bottom shows the item, and
// when the cart's count goes up the next item's search opens. Skip skips one; its menu
// collapses the bar, hides it (until a reload brings the toast back), or finishes the
// list. Target in any other tab, with a list unfinished, shows a toast to continue it.
// The same link again picks up at the item you were on.
// It reads the cart's count and this page's address, and talks to no one.
(() => {
    const KEY = 'exist-grocery-list';
    const ACTIVE = 'exist-grocery-active';  // this tab walks the list
    const BLUE = '#027bcb';
    const load = () => JSON.parse(localStorage.getItem(KEY) || 'null');
    const save = (s) => localStorage.setItem(KEY, JSON.stringify(s));
    const count = () => {
        const a = document.querySelector('a[href*="/cart"][aria-label]');
        const n = a && a.getAttribute('aria-label').match(/\d+/);
        return n ? +n[0] : null;  // no number yet is not an empty cart
    };
    const search = (item) => 'https://www.target.com/s?searchTerm=' +
        encodeURIComponent(item.label.replace(/\s*\(.*$/, '').trim());
    const param = (name) => {
        const m = location.hash.match(new RegExp(name + '=([^&]*)'));
        return m ? decodeURIComponent(m[1]).split('|').map((x) => x.trim()) : null;
    };
    const el = (tag, css, text) => {
        const e = document.createElement(tag);
        e.style.cssText = 'box-sizing:border-box;margin:0;font-family:sans-serif;' + css;
        if (text) e.textContent = text;
        return e;
    };
    // Three drawn dots: a ⋯ character sits wherever the phone's font puts it.
    const dots = () => {
        const d = el('span', 'display:inline-flex;align-items:center;gap:3px;vertical-align:middle');
        for (let k = 0; k < 3; k++) d.appendChild(el('span', 'width:4px;height:4px;border-radius:2px;background:currentColor'));
        return d;
    };
    const pill = 'border:0;border-radius:6px;background:' + BLUE + ';color:#fff;font-weight:600;font-size:14px;padding:10px 16px';

    const list = param('exist-list');
    if (list) {
        const recipes = param('exist-recipes') || [];
        const items = list.filter(Boolean).map((x) => {
            const [label, aisle = '', refs = ''] = x.split('~');
            return { label, aisle, recipes: refs.split(',').filter(Boolean).map((i) => recipes[+i]).filter(Boolean) };
        });
        // The same link again picks up where it was left; a new one starts at the top.
        const was = load();
        const from = location.hash;
        const again = was && was.from === from;
        save(again ? was : { items, i: 0, from });
        sessionStorage.setItem(ACTIVE, '1');
        history.replaceState(null, '', location.pathname + location.search);
        if (again && was.i > 0) { location.replace(search(was.items[was.i])); return; }
    }
    const s = load();
    if (!s || !s.items.length) return;
    s.items = s.items.map((x) => (typeof x === 'string' ? { label: x, aisle: '', recipes: [] } : x));  // a 1.0 list

    if (sessionStorage.getItem(ACTIVE) !== '1') {
        const toast = el('div', 'position:fixed;left:12px;right:12px;bottom:12px;z-index:2147483647;display:flex;' +
            'align-items:center;gap:12px;padding:12px;border-radius:10px;background:#000;color:#fff;font-size:14px;' +
            'box-shadow:0 2px 12px rgba(0,0,0,.4)');
        toast.append(el('div', 'flex:1', `Unfinished grocery list · ${s.i + 1} of ${s.items.length}`),
            el('button', pill + ';flex:none', 'Continue'));
        toast.querySelector('button').addEventListener('click', () => {
            sessionStorage.setItem(ACTIVE, '1');
            location.assign(search(s.items[s.i]));
        });
        document.body.appendChild(toast);
        setTimeout(() => toast.remove(), 6000);
        return;
    }

    const item = s.items[s.i];
    const bar = el('div', 'position:fixed;left:0;right:0;bottom:0;z-index:2147483647;display:flex;align-items:center;' +
        'gap:10px;height:72px;padding:0 12px;background:#000;color:#fff;font-size:14px;line-height:1.3;' +
        'box-shadow:0 -2px 8px rgba(0,0,0,.3)');
    const more = el('button', 'flex:none;display:flex;align-items:center;justify-content:center;width:36px;height:36px;' +
        'padding:0;border:0;border-radius:18px;background:#222;color:#fff');
    more.appendChild(dots());
    const text = el('div', 'flex:1;min-width:0');
    text.append(
        el('div', 'color:#47bcff;font-size:12px', `${s.i + 1} of ${s.items.length}${item.aisle ? ' · ' + item.aisle : ''}`),
        el('div', 'font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis', item.label),
        el('div', 'font-size:12px;opacity:.8;white-space:nowrap;overflow:hidden;text-overflow:ellipsis',
            item.recipes.length ? 'for ' + item.recipes.join(', ') : ''));
    const skip = el('button', pill + ';flex:none', 'Skip ›');
    bar.append(more, text, skip);
    const dot = el('button', 'position:fixed;right:12px;bottom:12px;z-index:2147483647;min-height:48px;padding:12px 20px;' +
        `border:2px solid ${BLUE};border-radius:24px;background:#000;color:#fff;font-weight:600;font-size:16px;` +
        'display:none;align-items:center;gap:10px;box-shadow:0 2px 8px rgba(0,0,0,.3)', `${s.i + 1}/${s.items.length}`);
    dot.appendChild(dots());
    const menu = el('div', 'position:fixed;right:12px;z-index:2147483647;display:none;flex-direction:column;min-width:180px;' +
        `border:2px solid ${BLUE};border-radius:10px;background:#000;overflow:hidden;box-shadow:0 2px 12px rgba(0,0,0,.4)`);
    const option = (label, act) => {
        const b = el('button', 'padding:14px 16px;border:0;border-bottom:1px solid #222;background:#000;color:#fff;' +
            'font-size:15px;text-align:left', label);
        b.addEventListener('click', () => { menu.style.display = 'none'; act(); });
        menu.appendChild(b);
        return b;
    };
    document.body.append(bar, dot, menu);

    let timer = null;
    const remove = () => {
        clearInterval(timer);
        bar.remove(); dot.remove(); menu.remove();
        document.body.style.paddingBottom = '';
    };
    const toggle = option('Collapse', () => fold(!s.min));
    option('Hide until reload', () => { sessionStorage.removeItem(ACTIVE); remove(); });
    option('Finish list', () => { localStorage.removeItem(KEY); sessionStorage.removeItem(ACTIVE); remove(); });
    const fold = (min) => {
        s.min = min;
        save(s);
        bar.style.display = min ? 'none' : 'flex';
        dot.style.display = min ? 'flex' : 'none';
        menu.style.bottom = min ? '72px' : '84px';
        toggle.textContent = min ? 'Expand' : 'Collapse';
        document.body.style.paddingBottom = min ? '' : '72px';
    };
    const open = () => { menu.style.display = menu.style.display === 'flex' ? 'none' : 'flex'; };
    more.addEventListener('click', open);
    dot.addEventListener('click', open);
    fold(!!s.min);

    let moving = false;
    const next = () => {
        if (moving) return;
        moving = true;
        s.i += 1;
        if (s.i >= s.items.length) {
            localStorage.removeItem(KEY);
            sessionStorage.removeItem(ACTIVE);
            fold(false);
            text.replaceChildren(el('div', 'font-weight:600', 'List done ✓'));
            skip.remove(); more.remove();
            setTimeout(remove, 4000);
            return;
        }
        save(s);
        location.assign(search(s.items[s.i]));
    };
    skip.addEventListener('click', next);

    // The cart's count once the page has settled is where this page starts: while it
    // loads, Target shows the cart without its number for a moment.
    let start = null;
    setTimeout(() => {
        timer = setInterval(() => {
            const n = count();
            if (n === null) return;
            if (start === null || n < start) { start = n; return; }
            if (n > start) { start = n; setTimeout(next, 1200); }
        }, 1000);
    }, 2500);
})();
