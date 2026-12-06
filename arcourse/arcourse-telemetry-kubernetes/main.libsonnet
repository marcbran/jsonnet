local telemetry =
  local time = {
    now(): std.native('invoke:time')('now', []),
    addDuration(epochMs, spec): std.native('invoke:time')('addDuration', [epochMs, spec]),
    parse(value, layout): std.native('invoke:time')('parse', [value, layout]),
    format(epochMs, layout): std.native('invoke:time')('format', [epochMs, layout]),
  };
  local telemetry = {
    query(items): std.native('invoke:telemetry')('query', [items]),
    fetch(type, datasource, id): std.native('invoke:telemetry')('fetch', [type, datasource, id]),
  };
  local chain =
    local root = import 'root';

    local capitalize(s) = std.asciiUpper(s[0:1]) + s[1:];
    local eqMatcher(label, var) = label + '="%(' + var + ')s"';
    local excludeMatcher(label) = label + '!=""';
    local matcherClause(parts) = std.join(', ', parts);
    local promote(arr, idx, val) = arr[:idx] + [val] + arr[idx + 1:];

    local chain(node, calls) = std.foldl(function(n, call) n[call[0]](call[1]), calls, node);
    local chainFields(node, fields) = std.foldl(function(n, f) n[f], fields, node);
    local walkPath(node, path, values) = std.foldl(
      function(acc, seg)
        if std.startsWith(seg, '$') then { node: acc.node[seg[1:]](values[acc.i]), i: acc.i + 1 }
        else { node: acc.node[seg], i: acc.i },
      path,
      { node: node, i: 0 }
    ).node;

    local accs(labels, vars) =
      local n = std.length(labels);
      local initialMatchers = [excludeMatcher(label) for label in labels];
      std.foldl(
        function(acc, i)
          acc + [
            if i == 0 then { ancestorVars: [], matchers: initialMatchers } else
              local prev = acc[i - 1];
              {
                ancestorVars: prev.ancestorVars + [vars[i - 1]],
                matchers: promote(prev.matchers, i - 1, eqMatcher(labels[i - 1], vars[i - 1])),
              },
          ],
        std.range(0, n),
        []
      );

    {
      root: root,
      capitalize: capitalize,
      eqMatcher: eqMatcher,
      excludeMatcher: excludeMatcher,
      matcherClause: matcherClause,
      promote: promote,
      chain: chain,
      chainFields: chainFields,
      walkPath: walkPath,
      accs: accs,
    };
  local timeRange =
    local navScript = |||
      const UNITS = [['w', 6048e5], ['d', 864e5], ['h', 36e5], ['m', 6e4], ['s', 1e3]];
      const UNIT_MS = Object.fromEntries(UNITS);

      function parseOffset(value) {
        const match = /^now(?:([+-])((?:\d+[smhdw])+))?$/.exec(value);
        if (!match) return null;
        if (!match[2]) return 0;
        let magnitude = 0;
        for (const [, amount, unit] of match[2].matchAll(/(\d+)([smhdw])/g)) {
          magnitude += parseInt(amount, 10) * UNIT_MS[unit];
        }
        return match[1] === '+' ? -magnitude : magnitude;
      }

      function resolve(value, nowMs) {
        const offset = parseOffset(value);
        if (offset !== null) return nowMs - offset;
        const parsed = Date.parse(value);
        return isNaN(parsed) ? nowMs : parsed;
      }

      function formatOffset(offsetMs) {
        if (offsetMs === 0) return 'now';
        if (offsetMs % 1000 !== 0) return null;
        const sign = offsetMs > 0 ? '-' : '+';
        let magnitude = Math.abs(offsetMs);
        let parts = '';
        for (const [unit, unitMs] of UNITS) {
          const count = Math.floor(magnitude / unitMs);
          if (count > 0) {
            parts += `${count}${unit}`;
            magnitude -= count * unitMs;
          }
        }
        return `now${sign}${parts}`;
      }

      function formatValue(originalValue, newEpochMs, nowMs) {
        if (parseOffset(originalValue) !== null) {
          const relative = formatOffset(nowMs - newEpochMs);
          if (relative !== null) return relative;
        }
        return new Date(Math.round(newEpochMs)).toISOString();
      }

      function clampToNow(from, to, nowMs) {
        if (to <= nowMs) return { from, to };
        const overshoot = to - nowMs;
        return { from: from - overshoot, to: to - overshoot };
      }

      function shiftRange(fromValue, toValue, direction, nowMs) {
        const from = resolve(fromValue, nowMs);
        const to = resolve(toValue, nowMs);
        const delta = (to - from) * direction;
        const clamped = clampToNow(from + delta, to + delta, nowMs);
        return {
          from: formatValue(fromValue, clamped.from, nowMs),
          to: formatValue(toValue, clamped.to, nowMs),
        };
      }

      function zoomOutRange(fromValue, toValue, nowMs) {
        const from = resolve(fromValue, nowMs);
        const to = resolve(toValue, nowMs);
        const delta = (to - from) / 2;
        const clamped = clampToNow(from - delta, to + delta, nowMs);
        return {
          from: formatValue(fromValue, clamped.from, nowMs),
          to: formatValue(toValue, clamped.to, nowMs),
        };
      }

      function coverRange(fromValue, toValue, edgeMs, direction, nowMs) {
        const size = resolve(toValue, nowMs) - resolve(fromValue, nowMs);
        const rawFrom = direction < 0 ? edgeMs - size : edgeMs;
        const rawTo = direction < 0 ? edgeMs : edgeMs + size;
        const clamped = clampToNow(rawFrom, rawTo, nowMs);
        return {
          from: new Date(Math.round(clamped.from)).toISOString(),
          to: new Date(Math.round(clamped.to)).toISOString(),
        };
      }

      function pad2(n) {
        return String(n).padStart(2, '0');
      }

      function formatLocal(epochMs) {
        const d = new Date(epochMs);
        return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`;
      }

      function formatLocalDate(epochMs) {
        return formatLocal(epochMs).slice(0, 10);
      }

      function displayValue(value, nowMs) {
        return parseOffset(value) === null ? formatLocal(resolve(value, nowMs)) : value;
      }

      function dateOnlyValue(value, nowMs) {
        return parseOffset(value) === null ? formatLocalDate(resolve(value, nowMs)) : '';
      }

      function combineDatePart(dateOnly, currentValue) {
        let timePart = '00:00:00';
        if (parseOffset(currentValue) === null) {
          const parsed = new Date(Date.parse(currentValue));
          if (!isNaN(parsed.getTime())) timePart = `${pad2(parsed.getHours())}:${pad2(parsed.getMinutes())}:${pad2(parsed.getSeconds())}`;
        }
        return `${dateOnly} ${timePart}`;
      }

      if (typeof HTMLElement !== 'undefined') {
        class TimeRangeNav extends HTMLElement {
          static get observedAttributes() {
            return ['from', 'to', 'result-from', 'result-to'];
          }

          connectedCallback() {
            this.attachShadow({ mode: 'open' });
            this.shadowRoot.innerHTML = `
              <style>
                :host {
                  display: flex;
                  justify-content: flex-end;
                  font-family: monospace;
                  font-size: 1.05em;
                  margin-bottom: 0.75em;
                }
                .chip {
                  display: flex;
                  align-items: stretch;
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  overflow: hidden;
                  background: var(--container-low-color);
                }
                .chip > * {
                  display: flex;
                  align-items: center;
                  line-height: 1;
                  padding: 0.4em 0.6em;
                  border: none;
                  border-right: 1px solid var(--border-color);
                  border-radius: 0;
                  background: transparent;
                }
                .chip > *:last-child {
                  border-right: none;
                }
                .chip > button {
                  width: 2.6rem;
                  height: 2.6rem;
                  padding: 0;
                  justify-content: center;
                  font-size: 2.1em;
                  cursor: pointer;
                }
                #label {
                  cursor: pointer;
                  height: 2.6rem;
                  padding-top: 0;
                  padding-bottom: 0;
                }
                button, input[type="text"] {
                  background: var(--background-color);
                  color: inherit;
                  border: 1px solid var(--border-color);
                  border-radius: 0.3em;
                  font: inherit;
                  padding: 0.15em 0.5em;
                }
                button {
                  cursor: pointer;
                }
                dialog {
                  position: fixed;
                  inset: auto;
                  margin: 0;
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 1em 1.2em;
                  background: var(--background-color);
                  color: inherit;
                  font-family: monospace;
                  font-size: 0.9rem;
                }
                dialog::backdrop {
                  background: transparent;
                }
                dialog button, dialog input[type="text"] {
                  padding: 0.3em 0.6em;
                }
                dialog[open] {
                  display: flex;
                  flex-direction: column;
                  gap: 0.75em;
                }
                dialog .row {
                  display: flex;
                  flex-direction: column;
                  gap: 0.3em;
                }
                dialog .field {
                  display: flex;
                  gap: 0.3em;
                }
                dialog .field input[type="text"] {
                  flex: 1;
                  min-width: 13em;
                }
                dialog input:focus {
                  outline: none;
                }
                dialog .date-wrap {
                  position: relative;
                  display: inline-flex;
                }
                dialog .date-btn {
                  padding: 0.35em 0.5em;
                  cursor: pointer;
                }
                dialog .date-wrap input[type="date"] {
                  position: absolute;
                  inset: 0;
                  width: 100%;
                  height: 100%;
                  padding: 0;
                  border: none;
                  opacity: 0;
                  pointer-events: none;
                }
                dialog .actions {
                  display: flex;
                  justify-content: flex-end;
                  gap: 0.6em;
                  margin-top: 0.75em;
                }
              </style>
              <div class="chip">
                <button id="back" type="button" title="Shift back one window">&laquo;</button>
                <button id="back-cover" type="button" title="Older (continue from returned range)">&lsaquo;</button>
                <span id="label" title="Edit time range"></span>
                <button id="forward-cover" type="button" title="Newer (continue from returned range)">&rsaquo;</button>
                <button id="forward" type="button" title="Shift forward one window">&raquo;</button>
                <button id="zoom-out" type="button" title="Zoom out">&#8854;</button>
              </div>
              <dialog id="modal">
                <div class="row">
                  <label for="from-input">From</label>
                  <div class="field">
                    <input type="text" id="from-input">
                    <div class="date-wrap">
                      <button type="button" class="date-btn" id="from-date-btn" aria-label="Pick from date">&#128197;</button>
                      <input type="date" id="from-date" tabindex="-1" aria-hidden="true">
                    </div>
                  </div>
                </div>
                <div class="row">
                  <label for="to-input">To</label>
                  <div class="field">
                    <input type="text" id="to-input">
                    <div class="date-wrap">
                      <button type="button" class="date-btn" id="to-date-btn" aria-label="Pick to date">&#128197;</button>
                      <input type="date" id="to-date" tabindex="-1" aria-hidden="true">
                    </div>
                  </div>
                </div>
                <div class="actions">
                  <button type="button" id="apply">Apply</button>
                </div>
              </dialog>
            `;
            this.shadowRoot.getElementById('back').addEventListener('click', () => this.shift(-1));
            this.shadowRoot.getElementById('forward').addEventListener('click', () => this.shift(1));
            this.shadowRoot.getElementById('back-cover').addEventListener('click', () => this.cover(-1));
            this.shadowRoot.getElementById('forward-cover').addEventListener('click', () => this.cover(1));
            this.shadowRoot.getElementById('zoom-out').addEventListener('click', () => this.zoomOut());
            this.shadowRoot.getElementById('label').addEventListener('click', () => this.openModal());
            this.shadowRoot.getElementById('apply').addEventListener('click', () => this.applyModal());
            this.shadowRoot.getElementById('modal').addEventListener('click', (e) => {
              if (e.target === e.currentTarget) this.closeModal();
            });
            this.shadowRoot.getElementById('from-date').addEventListener('change', (e) => this.applyDatePart('from', e.target.value));
            this.shadowRoot.getElementById('to-date').addEventListener('change', (e) => this.applyDatePart('to', e.target.value));
            this.shadowRoot.getElementById('from-date-btn').addEventListener('click', () => this.shadowRoot.getElementById('from-date').showPicker());
            this.shadowRoot.getElementById('to-date-btn').addEventListener('click', () => this.shadowRoot.getElementById('to-date').showPicker());
            this.updateLabel();
            this.updateCoverButtons();
          }

          attributeChangedCallback() {
            this.updateLabel();
            this.updateCoverButtons();
          }

          updateCoverButtons() {
            if (!this.shadowRoot) return;
            const back = this.shadowRoot.getElementById('back-cover');
            const forward = this.shadowRoot.getElementById('forward-cover');
            if (back) back.style.display = this.hasAttribute('result-from') ? '' : 'none';
            if (forward) forward.style.display = this.hasAttribute('result-to') ? '' : 'none';
          }

          updateLabel() {
            const label = this.shadowRoot && this.shadowRoot.getElementById('label');
            if (!label) return;
            const nowMs = Date.now();
            const from = displayValue(this.getAttribute('from'), nowMs);
            const to = displayValue(this.getAttribute('to'), nowMs);
            label.textContent = `${from} to ${to}`;
          }

          navigateTo(newFrom, newTo) {
            const url = new URL(window.location.href);
            url.searchParams.set('from', newFrom);
            url.searchParams.set('to', newTo);
            window.location.href = url.toString();
          }

          shift(direction) {
            const range = shiftRange(this.getAttribute('from'), this.getAttribute('to'), direction, Date.now());
            this.navigateTo(range.from, range.to);
          }

          cover(direction) {
            const edge = direction < 0 ? this.getAttribute('result-from') : this.getAttribute('result-to');
            if (edge === null) return;
            const range = coverRange(this.getAttribute('from'), this.getAttribute('to'), Number(edge), direction, Date.now());
            this.navigateTo(range.from, range.to);
          }

          zoomOut() {
            const range = zoomOutRange(this.getAttribute('from'), this.getAttribute('to'), Date.now());
            this.navigateTo(range.from, range.to);
          }

          openModal() {
            const nowMs = Date.now();
            this.shadowRoot.getElementById('from-input').value = displayValue(this.getAttribute('from'), nowMs);
            this.shadowRoot.getElementById('to-input').value = displayValue(this.getAttribute('to'), nowMs);
            this.shadowRoot.getElementById('from-date').value = dateOnlyValue(this.getAttribute('from'), nowMs);
            this.shadowRoot.getElementById('to-date').value = dateOnlyValue(this.getAttribute('to'), nowMs);
            const modal = this.shadowRoot.getElementById('modal');
            const rect = this.getBoundingClientRect();
            modal.style.top = `${rect.bottom + 4}px`;
            modal.style.right = `${window.innerWidth - rect.right}px`;
            modal.showModal();
          }

          closeModal() {
            this.shadowRoot.getElementById('modal').close();
          }

          applyDatePart(field, dateOnly) {
            if (!dateOnly) return;
            const input = this.shadowRoot.getElementById(`${field}-input`);
            input.value = combineDatePart(dateOnly, input.value);
          }

          applyModal() {
            const nowMs = Date.now();
            const fromValue = this.shadowRoot.getElementById('from-input').value;
            const toValue = this.shadowRoot.getElementById('to-input').value;
            const from = formatValue(fromValue, resolve(fromValue, nowMs), nowMs);
            const to = formatValue(toValue, resolve(toValue, nowMs), nowMs);
            this.navigateTo(from, to);
          }
        }

        if (!customElements.get('time-range-nav')) customElements.define('time-range-nav', TimeRangeNav);
      }

      if (typeof module !== 'undefined' && module.exports) {
        module.exports = { parseOffset, resolve, formatOffset, formatValue, shiftRange, zoomOutRange, coverRange, formatLocal, formatLocalDate, displayValue, dateOnlyValue, combineDatePart };
      }
    |||;

    local element = {
      local c = self,
      from:: error 'element requires from',
      to:: error 'element requires to',
      resultFrom:: null,
      resultTo:: null,
      html: {
        element: 'time-range-nav',
        attributes: { from: c.from, to: c.to }
                    + (if c.resultFrom != null then { 'result-from': std.toString(c.resultFrom) } else {})
                    + (if c.resultTo != null then { 'result-to': std.toString(c.resultTo) } else {}),
      },
    };

    local script = { html: { element: 'script', children: [{ html: navScript }] } };

    {
      paramSpecs: [
        { name: 'from', type: 'string', default: 'now-1h' },
        { name: 'to', type: 'string', default: 'now' },
      ],
      element: element,
      script: script,
      nav: {
        local c = self,
        from:: error 'nav requires from',
        to:: error 'nav requires to',
        resultFrom:: null,
        resultTo:: null,
        html: [
          (element { from:: c.from, to:: c.to, resultFrom:: c.resultFrom, resultTo:: c.resultTo }).html,
          script.html,
        ],
      },
    };
  local g =
    local failure =
      local isFailure(value) = std.isObject(value) && std.objectHas(value, '_failure');

      {
        isFailure: isFailure,
        withFailure: {
          _failure:: if isFailure(std.get(self, 'response')) then self.response._failure else null,
        },
      };
    local url(u) = std.native('invoke:url')('format', [u]);

    local isVar(seg) = std.length(seg) > 0 && seg[0] == '$';
    local varNameOf(seg) = std.substr(seg, 1, std.length(seg) - 1);

    local varValue(node, name) =
      if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else node[name];

    local resolvePath(node, path) =
      std.join('.', ['root'] + [
        if isVar(p) then varNameOf(p) + '("' + varValue(node, varNameOf(p)) + '")'
        else p
        for p in path
      ]);

    local urlPathSegments(node, path) =
      ['root'] + std.flatMap(
        function(p)
          if isVar(p) then [varNameOf(p), varValue(node, varNameOf(p))]
          else [p],
        path
      );

    local specDefaults(specs) = {
      [spec.name]: spec.default
      for spec in specs
      if std.objectHas(spec, 'default') && spec.default != null
    };

    local nonDefaultParams(node) =
      local params = node._params;
      if std.length(params) == 0 then {}
      else
        local defaults = node._defaultParams;
        {
          [k]: params[k]
          for k in std.objectFields(params)
          if !std.objectHas(defaults, k) || defaults[k] != params[k]
        };

    local mergeLayers(base, layers) =
      std.foldl(function(acc, l) acc + l, layers, base);

    local varFields(vars, shadowed) =
      { [v]: vars[v] for v in std.objectFields(vars) if !std.member(shadowed, v) } + { _vars:: { [v]: vars[v] for v in shadowed } };

    local shadowedVars(path, layers, exclude=[]) =
      local merged = mergeLayers({}, layers);
      exclude + [
        v
        for v in std.map(varNameOf, std.filter(isVar, path))
        if !std.member(exclude, v) && std.objectHasAll(merged, v)
      ];

    local node(path, body={}, vars={}, shadowed=[]) =
      local layers = if std.isArray(body) then body else [body];
      local pathVars = std.map(varNameOf, std.filter(isVar, path));
      local base = { _params:: specDefaults(std.get(self, '_paramSpecs', [])) };
      local requiredVars = { [var]: error 'variable %s is required' % var for var in pathVars };
      mergeLayers(if std.length(pathVars) == 0 || std.length(vars) > 0 then base else requiredVars + base, layers) +
      {
        _node: true,
        _pathTemplate:: path,
        _defaultParams:: super._params,
        _evalPath:: resolvePath(self, path),
        _queryPath:: local n = self; url({ path: urlPathSegments(n, path), params: nonDefaultParams(n) }),
      } +
      (if std.length(shadowed) == 0 then vars else varFields(vars, shadowed));

    local intermediate(path, vars, exclude=[]) =
      std.foldl(
        function(acc, v) if std.member(exclude, v) then acc else acc { [v]:: vars[v] },
        std.objectFields(vars),
        if std.length(exclude) == 0 then { _pathTemplate:: path }
        else { _pathTemplate:: path, _vars:: { [v]: vars[v] for v in exclude } }
      );

    local toLayers(nodeSpecs) =
      std.flatMap(
        function(spec)
          local bodies = std.slice(spec, 1, null, 1);
          local effective = if std.length(bodies) == 0 then [{}] else bodies;
          [{ path: spec[0], fullPath: spec[0], layer: b } for b in effective],
        nodeSpecs,
      );

    local shape(layers) =
      local build(ls) =
        local firstSegments(ls) =
          std.set([l.path[0] for l in ls if std.length(l.path) > 0], function(k) k);
        {
          leafs: [l.index for l in ls if std.length(l.path) == 0],
          children: {
            [k]: build([
              l { path: std.slice(l.path, 1, null, 1) }
              for l in ls
              if std.length(l.path) > 0 && l.path[0] == k
            ])
            for k in firstSegments(ls)
          },
        };
      build([{ path: layers[i].path, index: i } for i in std.range(0, std.length(layers) - 1)]);

    local instantiateFromShape(shapeNode, layers, defaultView={}, vars={}, path=[]) =
      local withDefaultView(obj) =
        if std.objectHasAll(obj, '_view') then obj else obj + defaultView;
      local leafs = [layers[i] for i in shapeNode.leafs];
      local children = {
        [if isVar(k) then varNameOf(k) else k]:
          if isVar(k) then
            local vName = varNameOf(k);
            function(val) instantiateFromShape(shapeNode.children[k], layers, defaultView, vars { [vName]: val }, path + [k])
          else
            instantiateFromShape(shapeNode.children[k], layers, defaultView, vars, path + [k])
        for k in std.objectFields(shapeNode.children)
      };
      local conflicts = [v for v in std.objectFields(vars) if std.objectHas(children, v)];
      if std.length(leafs) == 0 then withDefaultView(intermediate(path, vars, conflicts) + children)
      else
        local leafLayers = [l.layer for l in leafs];
        withDefaultView(node(leafs[0].fullPath, leafLayers, vars, shadowedVars(path, leafLayers, conflicts)) + children);

    local rootFromShape(layers, compiledShape, defaultView={}) =
      local withDefaultView(obj) =
        if std.objectHasAll(obj, '_view') then obj else obj + defaultView;
      withDefaultView(node([]) + instantiateFromShape(compiledShape, layers, defaultView));

    local graphFromShape(nodeSpecs, compiledShape, defaultView={}) =
      rootFromShape(toLayers(nodeSpecs), compiledShape, defaultView);

    local graph(nodeSpecs, defaultView={}) =
      local layers = toLayers(nodeSpecs);
      rootFromShape(layers, shape(layers), defaultView);

    {
      node: node,
      intermediate: intermediate,
      shadowedVars: shadowedVars,
      graph: graph,
      toLayers: toLayers,
      shape: shape,
      graphFromShape: graphFromShape,
      failure: failure,
    };

  local queryLib =
    local g =
      local failure =
        local isFailure(value) = std.isObject(value) && std.objectHas(value, '_failure');

        {
          isFailure: isFailure,
          withFailure: {
            _failure:: if isFailure(std.get(self, 'response')) then self.response._failure else null,
          },
        };
      local url(u) = std.native('invoke:url')('format', [u]);

      local isVar(seg) = std.length(seg) > 0 && seg[0] == '$';
      local varNameOf(seg) = std.substr(seg, 1, std.length(seg) - 1);

      local varValue(node, name) =
        if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else node[name];

      local resolvePath(node, path) =
        std.join('.', ['root'] + [
          if isVar(p) then varNameOf(p) + '("' + varValue(node, varNameOf(p)) + '")'
          else p
          for p in path
        ]);

      local urlPathSegments(node, path) =
        ['root'] + std.flatMap(
          function(p)
            if isVar(p) then [varNameOf(p), varValue(node, varNameOf(p))]
            else [p],
          path
        );

      local specDefaults(specs) = {
        [spec.name]: spec.default
        for spec in specs
        if std.objectHas(spec, 'default') && spec.default != null
      };

      local nonDefaultParams(node) =
        local params = node._params;
        if std.length(params) == 0 then {}
        else
          local defaults = node._defaultParams;
          {
            [k]: params[k]
            for k in std.objectFields(params)
            if !std.objectHas(defaults, k) || defaults[k] != params[k]
          };

      local mergeLayers(base, layers) =
        std.foldl(function(acc, l) acc + l, layers, base);

      local varFields(vars, shadowed) =
        { [v]: vars[v] for v in std.objectFields(vars) if !std.member(shadowed, v) } + { _vars:: { [v]: vars[v] for v in shadowed } };

      local shadowedVars(path, layers, exclude=[]) =
        local merged = mergeLayers({}, layers);
        exclude + [
          v
          for v in std.map(varNameOf, std.filter(isVar, path))
          if !std.member(exclude, v) && std.objectHasAll(merged, v)
        ];

      local node(path, body={}, vars={}, shadowed=[]) =
        local layers = if std.isArray(body) then body else [body];
        local pathVars = std.map(varNameOf, std.filter(isVar, path));
        local base = { _params:: specDefaults(std.get(self, '_paramSpecs', [])) };
        local requiredVars = { [var]: error 'variable %s is required' % var for var in pathVars };
        mergeLayers(if std.length(pathVars) == 0 || std.length(vars) > 0 then base else requiredVars + base, layers) +
        {
          _node: true,
          _pathTemplate:: path,
          _defaultParams:: super._params,
          _evalPath:: resolvePath(self, path),
          _queryPath:: local n = self; url({ path: urlPathSegments(n, path), params: nonDefaultParams(n) }),
        } +
        (if std.length(shadowed) == 0 then vars else varFields(vars, shadowed));

      local intermediate(path, vars, exclude=[]) =
        std.foldl(
          function(acc, v) if std.member(exclude, v) then acc else acc { [v]:: vars[v] },
          std.objectFields(vars),
          if std.length(exclude) == 0 then { _pathTemplate:: path }
          else { _pathTemplate:: path, _vars:: { [v]: vars[v] for v in exclude } }
        );

      local toLayers(nodeSpecs) =
        std.flatMap(
          function(spec)
            local bodies = std.slice(spec, 1, null, 1);
            local effective = if std.length(bodies) == 0 then [{}] else bodies;
            [{ path: spec[0], fullPath: spec[0], layer: b } for b in effective],
          nodeSpecs,
        );

      local shape(layers) =
        local build(ls) =
          local firstSegments(ls) =
            std.set([l.path[0] for l in ls if std.length(l.path) > 0], function(k) k);
          {
            leafs: [l.index for l in ls if std.length(l.path) == 0],
            children: {
              [k]: build([
                l { path: std.slice(l.path, 1, null, 1) }
                for l in ls
                if std.length(l.path) > 0 && l.path[0] == k
              ])
              for k in firstSegments(ls)
            },
          };
        build([{ path: layers[i].path, index: i } for i in std.range(0, std.length(layers) - 1)]);

      local instantiateFromShape(shapeNode, layers, defaultView={}, vars={}, path=[]) =
        local withDefaultView(obj) =
          if std.objectHasAll(obj, '_view') then obj else obj + defaultView;
        local leafs = [layers[i] for i in shapeNode.leafs];
        local children = {
          [if isVar(k) then varNameOf(k) else k]:
            if isVar(k) then
              local vName = varNameOf(k);
              function(val) instantiateFromShape(shapeNode.children[k], layers, defaultView, vars { [vName]: val }, path + [k])
            else
              instantiateFromShape(shapeNode.children[k], layers, defaultView, vars, path + [k])
          for k in std.objectFields(shapeNode.children)
        };
        local conflicts = [v for v in std.objectFields(vars) if std.objectHas(children, v)];
        if std.length(leafs) == 0 then withDefaultView(intermediate(path, vars, conflicts) + children)
        else
          local leafLayers = [l.layer for l in leafs];
          withDefaultView(node(leafs[0].fullPath, leafLayers, vars, shadowedVars(path, leafLayers, conflicts)) + children);

      local rootFromShape(layers, compiledShape, defaultView={}) =
        local withDefaultView(obj) =
          if std.objectHasAll(obj, '_view') then obj else obj + defaultView;
        withDefaultView(node([]) + instantiateFromShape(compiledShape, layers, defaultView));

      local graphFromShape(nodeSpecs, compiledShape, defaultView={}) =
        rootFromShape(toLayers(nodeSpecs), compiledShape, defaultView);

      local graph(nodeSpecs, defaultView={}) =
        local layers = toLayers(nodeSpecs);
        rootFromShape(layers, shape(layers), defaultView);

      {
        node: node,
        intermediate: intermediate,
        shadowedVars: shadowedVars,
        graph: graph,
        toLayers: toLayers,
        shape: shape,
        graphFromShape: graphFromShape,
        failure: failure,
      };

    function(time, telemetry)
      local rfc3339 = '2006-01-02T15:04:05Z07:00';
      local resolveTime(nowMs, value) =
        if value == 'now' then std.toString(nowMs)
        else if std.length(value) > 3 && std.substr(value, 0, 3) == 'now' then
          std.toString(time.addDuration(nowMs, std.substr(value, 3, std.length(value) - 3)))
        else
          std.toString(time.parse(value, rfc3339));

      function(datasource, items, from='now-1h', to='now')
        local nowMs = time.now();
        local resolvedFrom = resolveTime(nowMs, from);
        local resolvedTo = resolveTime(nowMs, to);
        local response = telemetry.query([
          item { datasource: datasource, from: resolvedFrom, to: resolvedTo }
          for item in items
        ]);
        local failures =
          if g.failure.isFailure(response) then [response]
          else [result for result in response.results if g.failure.isFailure(result)];
        if std.length(failures) > 0 then failures[0] else response { from: resolvedFrom, to: resolvedTo };
  local browseLib =
    local g =
      local failure =
        local isFailure(value) = std.isObject(value) && std.objectHas(value, '_failure');

        {
          isFailure: isFailure,
          withFailure: {
            _failure:: if isFailure(std.get(self, 'response')) then self.response._failure else null,
          },
        };
      local url(u) = std.native('invoke:url')('format', [u]);

      local isVar(seg) = std.length(seg) > 0 && seg[0] == '$';
      local varNameOf(seg) = std.substr(seg, 1, std.length(seg) - 1);

      local varValue(node, name) =
        if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else node[name];

      local resolvePath(node, path) =
        std.join('.', ['root'] + [
          if isVar(p) then varNameOf(p) + '("' + varValue(node, varNameOf(p)) + '")'
          else p
          for p in path
        ]);

      local urlPathSegments(node, path) =
        ['root'] + std.flatMap(
          function(p)
            if isVar(p) then [varNameOf(p), varValue(node, varNameOf(p))]
            else [p],
          path
        );

      local specDefaults(specs) = {
        [spec.name]: spec.default
        for spec in specs
        if std.objectHas(spec, 'default') && spec.default != null
      };

      local nonDefaultParams(node) =
        local params = node._params;
        if std.length(params) == 0 then {}
        else
          local defaults = node._defaultParams;
          {
            [k]: params[k]
            for k in std.objectFields(params)
            if !std.objectHas(defaults, k) || defaults[k] != params[k]
          };

      local mergeLayers(base, layers) =
        std.foldl(function(acc, l) acc + l, layers, base);

      local varFields(vars, shadowed) =
        { [v]: vars[v] for v in std.objectFields(vars) if !std.member(shadowed, v) } + { _vars:: { [v]: vars[v] for v in shadowed } };

      local shadowedVars(path, layers, exclude=[]) =
        local merged = mergeLayers({}, layers);
        exclude + [
          v
          for v in std.map(varNameOf, std.filter(isVar, path))
          if !std.member(exclude, v) && std.objectHasAll(merged, v)
        ];

      local node(path, body={}, vars={}, shadowed=[]) =
        local layers = if std.isArray(body) then body else [body];
        local pathVars = std.map(varNameOf, std.filter(isVar, path));
        local base = { _params:: specDefaults(std.get(self, '_paramSpecs', [])) };
        local requiredVars = { [var]: error 'variable %s is required' % var for var in pathVars };
        mergeLayers(if std.length(pathVars) == 0 || std.length(vars) > 0 then base else requiredVars + base, layers) +
        {
          _node: true,
          _pathTemplate:: path,
          _defaultParams:: super._params,
          _evalPath:: resolvePath(self, path),
          _queryPath:: local n = self; url({ path: urlPathSegments(n, path), params: nonDefaultParams(n) }),
        } +
        (if std.length(shadowed) == 0 then vars else varFields(vars, shadowed));

      local intermediate(path, vars, exclude=[]) =
        std.foldl(
          function(acc, v) if std.member(exclude, v) then acc else acc { [v]:: vars[v] },
          std.objectFields(vars),
          if std.length(exclude) == 0 then { _pathTemplate:: path }
          else { _pathTemplate:: path, _vars:: { [v]: vars[v] for v in exclude } }
        );

      local toLayers(nodeSpecs) =
        std.flatMap(
          function(spec)
            local bodies = std.slice(spec, 1, null, 1);
            local effective = if std.length(bodies) == 0 then [{}] else bodies;
            [{ path: spec[0], fullPath: spec[0], layer: b } for b in effective],
          nodeSpecs,
        );

      local shape(layers) =
        local build(ls) =
          local firstSegments(ls) =
            std.set([l.path[0] for l in ls if std.length(l.path) > 0], function(k) k);
          {
            leafs: [l.index for l in ls if std.length(l.path) == 0],
            children: {
              [k]: build([
                l { path: std.slice(l.path, 1, null, 1) }
                for l in ls
                if std.length(l.path) > 0 && l.path[0] == k
              ])
              for k in firstSegments(ls)
            },
          };
        build([{ path: layers[i].path, index: i } for i in std.range(0, std.length(layers) - 1)]);

      local instantiateFromShape(shapeNode, layers, defaultView={}, vars={}, path=[]) =
        local withDefaultView(obj) =
          if std.objectHasAll(obj, '_view') then obj else obj + defaultView;
        local leafs = [layers[i] for i in shapeNode.leafs];
        local children = {
          [if isVar(k) then varNameOf(k) else k]:
            if isVar(k) then
              local vName = varNameOf(k);
              function(val) instantiateFromShape(shapeNode.children[k], layers, defaultView, vars { [vName]: val }, path + [k])
            else
              instantiateFromShape(shapeNode.children[k], layers, defaultView, vars, path + [k])
          for k in std.objectFields(shapeNode.children)
        };
        local conflicts = [v for v in std.objectFields(vars) if std.objectHas(children, v)];
        if std.length(leafs) == 0 then withDefaultView(intermediate(path, vars, conflicts) + children)
        else
          local leafLayers = [l.layer for l in leafs];
          withDefaultView(node(leafs[0].fullPath, leafLayers, vars, shadowedVars(path, leafLayers, conflicts)) + children);

      local rootFromShape(layers, compiledShape, defaultView={}) =
        local withDefaultView(obj) =
          if std.objectHasAll(obj, '_view') then obj else obj + defaultView;
        withDefaultView(node([]) + instantiateFromShape(compiledShape, layers, defaultView));

      local graphFromShape(nodeSpecs, compiledShape, defaultView={}) =
        rootFromShape(toLayers(nodeSpecs), compiledShape, defaultView);

      local graph(nodeSpecs, defaultView={}) =
        local layers = toLayers(nodeSpecs);
        rootFromShape(layers, shape(layers), defaultView);

      {
        node: node,
        intermediate: intermediate,
        shadowedVars: shadowedVars,
        graph: graph,
        toLayers: toLayers,
        shape: shape,
        graphFromShape: graphFromShape,
        failure: failure,
      };

    function(query)
      local result(datasource, expr, from='now-5m', to='now') =
        local response = query(datasource, [{ type: 'promql', expr: expr, instant: true }], from, to);
        if g.failure.isFailure(response) then response else response.results[0];

      local labelValues(result, label) = [
        v
        for s in result.series
        for v in [std.get(s.labels, label, null)]
        if v != null
      ];

      local labelNames(result) =
        std.set(std.flattenArrays([
          [k for k in std.objectFields(s.labels) if k != '__name__']
          for s in result.series
        ]));

      local defaultGroup(n) = n._pathTemplate[std.length(n._pathTemplate) - 1];

      {
        result: result,
        labelValues: labelValues,
        labelNames: labelNames,
        defaultGroup: defaultGroup,
      };
  local nodesChartLib =
    local a =
      local c = {
        chart: {
          local c = self,
          option:: error 'Chart requires option',
          links:: {},
          width:: '100%',
          height:: '400px',
          darkTheme:: {
            color: ['#4c657e', '#856350', '#677d67', '#78607b', '#44756f', '#84734c', '#546a78', '#774b4b'],
            backgroundColor: 'transparent',
            textStyle: { color: '#ccc' },
            title: { textStyle: { color: '#ccc' }, subtextStyle: { color: '#999' } },
            legend: { textStyle: { color: '#ccc' } },
            tooltip: { backgroundColor: '#333', borderColor: '#555', textStyle: { color: '#ccc' } },
            grid: { borderColor: '#444' },
            categoryAxis: {
              axisLine: { lineStyle: { color: '#666' } },
              axisLabel: { color: '#ccc' },
              splitLine: { lineStyle: { color: ['#333'] } },
            },
            valueAxis: {
              axisLine: { lineStyle: { color: '#666' } },
              axisLabel: { color: '#ccc' },
              splitLine: { lineStyle: { color: ['#333'] } },
            },
            pie: {
              itemStyle: { borderColor: 'transparent' },
              label: { color: '#ccc', textBorderColor: 'transparent', textBorderWidth: 0 },
              labelLine: { lineStyle: { color: '#666' } },
            },
          },
          local payload = {
            option: { animation: false, backgroundColor: 'transparent' } + c.option,
            theme: c.darkTheme,
            links: c.links,
          },
          local configJson = std.strReplace(std.manifestJsonMinified(payload), '<', '\\u003c'),
          html: [
            {
              element: 'echarts-chart',
              attributes: { style: 'display: block; box-sizing: border-box; width: %s; height: %s;' % [c.width, c.height] },
              children: [
                {
                  element: 'script',
                  attributes: { type: 'application/json', class: 'echarts-config' },
                  children: [{ html: configJson }],
                },
              ],
            },
          ],
        },
        dashboard:
          local chart = {
            local c = self,
            option:: error 'Chart requires option',
            links:: {},
            width:: '100%',
            height:: '400px',
            darkTheme:: {
              color: ['#4c657e', '#856350', '#677d67', '#78607b', '#44756f', '#84734c', '#546a78', '#774b4b'],
              backgroundColor: 'transparent',
              textStyle: { color: '#ccc' },
              title: { textStyle: { color: '#ccc' }, subtextStyle: { color: '#999' } },
              legend: { textStyle: { color: '#ccc' } },
              tooltip: { backgroundColor: '#333', borderColor: '#555', textStyle: { color: '#ccc' } },
              grid: { borderColor: '#444' },
              categoryAxis: {
                axisLine: { lineStyle: { color: '#666' } },
                axisLabel: { color: '#ccc' },
                splitLine: { lineStyle: { color: ['#333'] } },
              },
              valueAxis: {
                axisLine: { lineStyle: { color: '#666' } },
                axisLabel: { color: '#ccc' },
                splitLine: { lineStyle: { color: ['#333'] } },
              },
              pie: {
                itemStyle: { borderColor: 'transparent' },
                label: { color: '#ccc', textBorderColor: 'transparent', textBorderWidth: 0 },
                labelLine: { lineStyle: { color: '#666' } },
              },
            },
            local payload = {
              option: { animation: false, backgroundColor: 'transparent' } + c.option,
              theme: c.darkTheme,
              links: c.links,
            },
            local configJson = std.strReplace(std.manifestJsonMinified(payload), '<', '\\u003c'),
            html: [
              {
                element: 'echarts-chart',
                attributes: { style: 'display: block; box-sizing: border-box; width: %s; height: %s;' % [c.width, c.height] },
                children: [
                  {
                    element: 'script',
                    attributes: { type: 'application/json', class: 'echarts-config' },
                    children: [{ html: configJson }],
                  },
                ],
              },
            ],
          };

          local style = |||
            @scope (.dashboard) {
              :scope {
                display: flex;
                width: 100%;
                box-sizing: border-box;
                gap: 1em;
              }
              .dashboard-branch {
                display: flex;
                box-sizing: border-box;
                min-width: 0;
                min-height: 0;
                gap: 1em;
              }
              .dashboard-panel {
                display: flex;
                box-sizing: border-box;
                min-width: 0;
                min-height: 0;
              }
            }
          |||;

          local direction(node) = if node.type == 'row' then 'row' else 'column';

          local layoutNode = {
            local c = self,
            node:: error 'LayoutNode requires node',
            html::
              if c.node.type == 'panel' then
                {
                  element: 'div',
                  attributes: { class: 'dashboard-panel', style: 'flex: %s 1 0%%;' % [c.node.flex] },
                  children: [
                    chart {
                      option:: c.node.chart.option,
                      links:: c.node.chart.links,
                      width:: '100%',
                      height:: '100%',
                    },
                  ],
                }
              else
                {
                  element: 'div',
                  attributes: {
                    class: 'dashboard-branch',
                    style: 'flex: %s 1 0%%; flex-direction: %s;' % [c.node.flex, direction(c.node)],
                  },
                  children: [
                    (layoutNode { node:: c.node.children[i] }).html
                    for i in std.range(0, std.length(c.node.children) - 1)
                  ],
                },
          };

          {
            local c = self,
            layout:: error 'Dashboard requires layout',
            height:: '600px',
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: {
                  class: 'dashboard',
                  style: 'flex-direction: %s; height: %s;' % [direction(c.layout), c.height],
                },
                children: [
                  (layoutNode { node:: c.layout.children[i] }).html
                  for i in std.range(0, std.length(c.layout.children) - 1)
                ],
              },
            ],
          },
        panel:
          local style = |||
            .deck:has(> .panel) {
              display: flex;
              align-items: stretch;
            }
            @scope (.panel) {
              :scope {
                display: block;
                width: 100%;
                box-sizing: border-box;
                padding: 0.25em;
              }
            }
          |||;

          {
            local c = self,
            child:: error 'Panel requires a child',
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: 'card panel' },
                children: [c.child],
              },
            ],
          },
      };
      local a =
        local failure =
          local isFailure(value) = std.isObject(value) && std.objectHas(value, '_failure');

          {
            isFailure: isFailure,
            withFailure: {
              _failure:: if isFailure(std.get(self, 'response')) then self.response._failure else null,
            },
          };
        local linkspecs =
          local url(u) = std.native('invoke:url')('format', [u]);

          local walk(current, remaining) =
            if std.length(remaining) == 0 then
              if std.type(current) == 'array' then current else [current]
            else
              local next =
                if std.type(current) == 'object' then std.get(current, remaining[0], null)
                else null;
              if next == null then []
              else if std.type(next) == 'array' then
                std.flatMap(function(item) walk(item, remaining[1:]), next)
              else
                walk(next, remaining[1:]);

          local itemPath(item, path) =
            std.foldl(
              function(acc, seg) if std.type(acc) == 'object' then std.get(acc, seg, null) else null,
              path,
              item
            );

          local keyLabels(keySegs, item) = [
            if std.objectHas(seg, 'const') then seg.const else std.toString(itemPath(item, seg.path))
            for seg in keySegs
          ];

          local nestEntries(entries, depth) =
            local nestGroup(group) =
              local ending = [e for e in group if std.length(e.labels) == depth + 1];
              local deeper = [e for e in group if std.length(e.labels) > depth + 1];
              if std.length(deeper) == 0 then ending[std.length(ending) - 1].value
              else if std.length(ending) == 0 then nestEntries(deeper, depth + 1)
              else ending[std.length(ending) - 1].value + nestEntries(deeper, depth + 1);
            local sorted = std.sort(entries, function(e) e.labels[depth]);
            local n = std.length(sorted);
            local starts = [i for i in std.range(0, n - 1) if i == 0 || sorted[i].labels[depth] != sorted[i - 1].labels[depth]];
            local bounds = starts + [n];
            {
              [sorted[bounds[j]].labels[depth]]: nestGroup(sorted[bounds[j]:bounds[j + 1]])
              for j in std.range(0, std.length(starts) - 1)
            };

          local splitPrefix(valueSegs) =
            if std.length(valueSegs) == 0 then { prefix: [], suffix: [] }
            else if std.objectHas(valueSegs[0], 'param') || std.objectHas(valueSegs[0], 'path') then { prefix: [], suffix: valueSegs }
            else
              local rest = splitPrefix(valueSegs[1:]);
              { prefix: [valueSegs[0]] + rest.prefix, suffix: rest.suffix };

          local originValue(node, name) =
            if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else node[name];

          local resolveBase(root, node, prefixSegs) =
            std.foldl(
              function(acc, seg)
                if std.objectHas(seg, 'const') then acc[seg.const]
                else acc[seg.origin](std.toString(originValue(node, seg.origin))),
              prefixSegs,
              root
            );

          local resolveKey(spec, item) =
            if std.type(spec) == 'string' then spec
            else
              local raw = itemPath(item, spec.path);
              if std.objectHas(spec, 'transform') then spec.transform(raw) else raw;

          local resolveFromBase(base, item, suffixSegs) =
            std.foldl(
              function(acc, seg)
                if std.objectHas(seg, 'param') then
                  acc[resolveKey(seg.param, item)](std.toString(itemPath(item, seg.path)))
                else if std.objectHas(seg, 'const') then
                  acc[seg.const]
                else
                  acc[resolveKey(seg, item)],
              suffixSegs,
              base
            );

          local resolvable(item, valueSegs) =
            std.all(
              [itemPath(item, seg.path) != null for seg in valueSegs if std.objectHas(seg, 'path')] +
              [
                itemPath(item, seg.param.path) != null
                for seg in valueSegs
                if std.objectHas(seg, 'param') && std.type(seg.param) == 'object'
              ]
            );

          local resolveLiteralSegment(node, item, seg) =
            if std.objectHas(seg, 'const') then seg.const
            else if std.objectHas(seg, 'origin') then std.toString(originValue(node, seg.origin))
            else resolveKey(seg, item);

          local resolveLiteralSegments(node, item, segs) =
            std.foldl(function(acc, seg) acc + resolveLiteralSegment(node, item, seg), segs, '');

          local resolveUrl(node, item, literal) =
            local query = std.get(literal, 'query', {});
            url({
              scheme: std.get(literal, 'scheme', null),
              host: resolveLiteralSegments(node, item, std.get(literal, 'host', [])),
              path: [resolveLiteralSegment(node, item, seg) for seg in std.get(literal, 'path', [])],
              params: { [k]: resolveLiteralSegments(node, item, query[k]) for k in std.objectFields(query) },
            });

          local urlSegments(literal) =
            std.get(literal, 'host', []) + std.get(literal, 'path', [])
            + std.flattenArrays([literal.query[k] for k in std.objectFields(std.get(literal, 'query', {}))]);

          local specEntries(node, spec, root) =
            if std.type(spec.value) == 'object' then
              local segs = urlSegments(spec.value);
              [
                if resolvable(item, segs)
                then { labels: keyLabels(spec.keys, item), value: resolveUrl(node, item, spec.value) }
                else null
                for item in walk(node.data, spec.at)
              ]
            else
              local split = splitPrefix(spec.value);
              local base = resolveBase(root, node, split.prefix);
              [
                if resolvable(item, spec.value)
                then { labels: keyLabels(spec.keys, item), value: resolveFromBase(base, item, split.suffix) }
                else null
                for item in walk(node.data, spec.at)
              ];

          local linksFromEntries(entriesPerSpec) =
            local entries = [e for entries in entriesPerSpec for e in entries if e != null];
            if std.length(entries) == 0 then {} else nestEntries(entries, 0);

          local buildLinks(node, specs, root=import 'root') =
            linksFromEntries([specEntries(node, spec, root) for spec in specs]);

          local rowLinksFor(node, specs, at) =
            local matches = [i for i in std.range(0, std.length(specs) - 1) if specs[i].at == at];
            if std.length(matches) == 0 then []
            else
              local entries =
                if std.objectHasAll(node, '_linkEntries') then node._linkEntries[matches[0]]
                else specEntries(node, specs[matches[0]], import 'root');
              [if e == null then null else e.value for e in entries];

          {
            buildLinks: buildLinks,
            rowLinksFor: rowLinksFor,
            withLinkSpecs: {
              linkSpecs:: [],
              _linkEntries:: [specEntries(self, spec, import 'root') for spec in self.linkSpecs],
              links: linksFromEntries(self._linkEntries),
            },
          };
        local c = {
          list:
            local style = |||
              @scope (.list) {
                :scope {
                  font-family: monospace;
                  display: inline-flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
                a {
                  color: var(--primary-color);
                  border-radius: 0.5em;
                }
                a:hover {
                  text-decoration: none;
                }
                a:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                ul {
                  list-style: none;
                  margin: 0;
                  padding: 0;
                }
                :scope.columns {
                  flex-direction: row;
                  flex-wrap: wrap;
                  align-items: flex-start;
                }
                .list-column {
                  display: flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
              }
            |||;

            local itemList = {
              local c = self,
              items:: error 'ItemList requires items',
              html: {
                element: 'ul',
                children: [
                  {
                    element: 'li',
                    children: [{
                      element: 'a',
                      attributes: { href: item.link } + (
                        if std.get(item, 'external', false)
                        then { target: '_blank', rel: 'noopener noreferrer' }
                        else {}
                      ),
                      children: [item.text],
                    }],
                  }
                  for item in c.items
                ],
              },
            };

            local card = {
              local c = self,
              title:: null,
              items:: error 'Card requires items',
              lines:: std.length(c.items) + (if c.title == null then 0 else 1),
              html: {
                element: 'nav',
                attributes: { class: 'card' },
                children:
                  (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                  + [itemList { items:: c.items }],
              },
            };

            local column = {
              local c = self,
              cards:: error 'Column requires cards',
              html: {
                element: 'div',
                attributes: { class: 'list-column' },
                children: [card.html for card in c.cards],
              },
            };

            local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

            local distribute(cards, count) =
              local target = lineCount(cards) / count;
              std.foldl(
                function(columns, card)
                  local last = columns[std.length(columns) - 1];
                  if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                  then columns + [[card]]
                  else columns[:std.length(columns) - 1] + [last + [card]],
                cards,
                [[]]
              );

            {
              local c = self,
              items:: error 'List requires items',
              groups:: [],
              columns:: 1,
              style:: '',
              local cards =
                (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
                + [card { title:: group.title, items:: group.items } for group in c.groups],
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'aside',
                  attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                  children:
                    if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                    else [card.html for card in cards],
                },
              ],
            },
          table:
            local style = |||
              @scope (.table-card) {
                :scope.card {
                  padding: 0.25em;
                }
                :scope {
                  display: inline-flex;
                  flex-direction: column;
                  align-items: flex-start;
                  gap: 0.5em;
                }
              }
              @scope (.table) {
                :scope {
                  border-collapse: separate;
                  border-spacing: 0;
                  font-family: monospace;
                }
                th {
                  color: var(--primary-color);
                  font-weight: bold;
                  padding: 0.3em 0.4em;
                  cursor: pointer;
                  user-select: none;
                  white-space: nowrap;
                }
                th:hover {
                  text-decoration: underline;
                }
                th.sort-asc::after {
                  content: ' ↑';
                }
                th.sort-desc::after {
                  content: ' ↓';
                }
                td {
                  padding: 0;
                  border-top: 2px solid transparent;
                  border-bottom: 2px solid transparent;
                }
                td:first-child {
                  border-left: 2px solid transparent;
                }
                td:last-child {
                  border-right: 2px solid transparent;
                }
                td > * {
                  display: block;
                  box-sizing: border-box;
                  height: 100%;
                  padding: 0.3em 0.4em;
                }
                td > a {
                  text-decoration: none;
                  color: var(--on-background-color);
                }
                tbody tr:has(a):hover {
                  background-color: var(--container-low-color);
                }
                tbody tr:has(a:focus) td {
                  background-color: var(--container-low-color);
                  border-color: var(--primary-color);
                }
                tbody tr:has(a:focus) td:first-child {
                  border-radius: 0.8em 0 0 0.8em;
                }
                tbody tr:has(a:focus) td:last-child {
                  border-radius: 0 0.8em 0.8em 0;
                }
                td > a:focus {
                  outline: none;
                }
                td.empty {
                  text-align: center;
                  opacity: 0.6;
                }
              }
              @scope (.table-pagination) {
                :scope {
                  display: flex;
                  align-items: stretch;
                  width: fit-content;
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  overflow: hidden;
                  background: var(--container-low-color);
                  font-family: monospace;
                }
                a, span.disabled {
                  display: flex;
                  align-items: center;
                  justify-content: center;
                  line-height: 1;
                  width: 2.6rem;
                  height: 2.6rem;
                  font-size: 1.4em;
                  border-right: 1px solid var(--border-color);
                  text-decoration: none;
                  color: var(--on-background-color);
                }
                a:last-child, span.disabled:last-child {
                  border-right: none;
                }
                a:hover {
                  background-color: var(--background-color);
                }
                span.disabled {
                  opacity: 0.4;
                }
              }
            |||;

            local sortScript = |||
              (function () {
                if (window.__tableSortBound) return;
                window.__tableSortBound = true;

                var observer = null;

                function headers(table) {
                  return Array.prototype.slice.call(table.querySelectorAll('thead th'));
                }

                function cellText(row, i) {
                  var td = row.children[i];
                  return td ? td.textContent.trim() : '';
                }

                function compare(a, b) {
                  var na = Number(a);
                  var nb = Number(b);
                  if (a !== '' && b !== '' && !isNaN(na) && !isNaN(nb)) return na - nb;
                  return a.localeCompare(b);
                }

                function apply(table) {
                  var ths = headers(table);
                  ths.forEach(function (th) { th.classList.remove('sort-asc', 'sort-desc'); });
                  var tbody = table.querySelector('tbody');
                  if (!tbody || tbody.querySelector('td.empty')) return;
                  var rows = Array.prototype.slice.call(tbody.querySelectorAll('tr'));
                  rows.forEach(function (r, idx) { if (r.dataset.order === undefined) r.dataset.order = String(idx); });
                  var key = window.hashParams.get('sort');
                  var desc = window.hashParams.get('dir') === 'desc';
                  var i = -1;
                  ths.forEach(function (th, idx) { if (th.dataset.col === key) i = idx; });
                  if (i >= 0) ths[i].classList.add(desc ? 'sort-desc' : 'sort-asc');
                  rows.sort(function (a, b) {
                    if (i < 0) return Number(a.dataset.order) - Number(b.dataset.order);
                    var r = compare(cellText(a, i), cellText(b, i));
                    return desc ? -r : r;
                  });
                  rows.forEach(function (r) { tbody.appendChild(r); });
                }

                function applyAll() {
                  if (observer) observer.disconnect();
                  document.querySelectorAll('table.table').forEach(apply);
                  if (observer) {
                    var target = document.getElementById('node') || document.body;
                    if (target) observer.observe(target, { childList: true, subtree: true });
                  }
                }

                document.addEventListener('click', function (e) {
                  var th = e.target.closest ? e.target.closest('th') : null;
                  if (!th || !th.dataset.col) return;
                  var table = th.closest('table.table');
                  if (!table) return;
                  var key = th.dataset.col;
                  var curKey = window.hashParams.get('sort');
                  var curDesc = window.hashParams.get('dir') === 'desc';
                  if (curKey !== key) {
                    window.hashParams.set('sort', key);
                    window.hashParams.remove('dir');
                  } else if (!curDesc) {
                    window.hashParams.set('dir', 'desc');
                  } else {
                    window.hashParams.remove('sort');
                    window.hashParams.remove('dir');
                  }
                  applyAll();
                });

                function init() {
                  observer = new MutationObserver(applyAll);
                  applyAll();
                }

                if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
                else init();
              })();
            |||;

            local slug(label) = std.asciiLower(std.strReplace(std.toString(label), ' ', '-'));

            local cellText(item, col) =
              local val = std.get(item, col.key, null);
              if val == null then '' else std.toString(val);

            local rowHref(target) =
              if std.type(target) == 'object' && std.objectHasAll(target, '_queryPath')
              then target._queryPath
              else null;

            local cell = {
              local c = self,
              item:: error 'Cell requires item',
              col:: error 'Cell requires col',
              href:: null,
              first:: true,
              local text = cellText(c.item, c.col),
              html:
                if c.href == null then
                  { element: 'span', children: [text] }
                else
                  { element: 'a', attributes: { href: c.href } + (if c.first then {} else { tabindex: '-1' }), children: [text] },
            };

            local emptyRow = {
              local c = self,
              columnCount:: error 'EmptyRow requires columnCount',
              html: {
                element: 'tr',
                children: [{
                  element: 'td',
                  attributes: { class: 'empty', colspan: std.max(1, c.columnCount) },
                  children: [{ element: 'span', children: ['No items'] }],
                }],
              },
            };

            local navLink = {
              local c = self,
              icon:: error 'NavLink requires icon',
              title:: error 'NavLink requires title',
              href:: null,
              html:
                if c.href == null then
                  { element: 'span', attributes: { class: 'disabled', title: c.title }, children: [c.icon] }
                else
                  { element: 'a', attributes: { href: c.href, title: c.title }, children: [c.icon] },
            };

            local paginationDirections = [
              { key: 'first', icon: '«', title: 'First page' },
              { key: 'prev', icon: '‹', title: 'Previous page' },
              { key: 'next', icon: '›', title: 'Next page' },
              { key: 'last', icon: '»', title: 'Last page' },
            ];

            local paginationNav = {
              local c = self,
              pagination:: null,
              local links = if c.pagination == null then {} else c.pagination,
              visible:: std.length(std.objectFields(links)) > 0,
              html: {
                element: 'div',
                attributes: { class: 'table-pagination' },
                children: [
                  local target = std.get(links, dir.key, null);
                  (navLink {
                     icon:: dir.icon,
                     title:: dir.title,
                     href:: if target == null then null else target._queryPath,
                   }).html
                  for dir in paginationDirections
                ],
              },
            };

            {
              local c = self,
              items:: error 'Table requires items',
              columns:: [],
              rowLinks:: [],
              pagination:: null,
              params:: null,
              local rows = if std.isArray(c.items) then c.items else [],
              local nav = paginationNav { pagination:: c.pagination },
              html: [
                { element: 'style', children: [style] },
              ] + (if c.params != null && c.params.visible then [c.params] else []) + [
                {
                  element: 'div',
                  attributes: { class: 'card table-card' },
                  children: [
                    {
                      element: 'table',
                      attributes: { class: 'table' },
                      children: [
                        {
                          element: 'thead',
                          children: [{
                            element: 'tr',
                            children: [
                              { element: 'th', attributes: { 'data-col': slug(col.label) }, children: [col.label] }
                              for col in c.columns
                            ],
                          }],
                        },
                        {
                          element: 'tbody',
                          children:
                            if std.length(rows) == 0 then [emptyRow { columnCount:: std.length(c.columns) }]
                            else [
                              local item = rows[r];
                              local href = rowHref(if r < std.length(c.rowLinks) then c.rowLinks[r] else null);
                              {
                                element: 'tr',
                                children: [
                                  { element: 'td', children: [cell { item:: item, col:: c.columns[i], href:: href, first:: i == 0 }] }
                                  for i in std.range(0, std.length(c.columns) - 1)
                                ],
                              }
                              for r in std.range(0, std.length(rows) - 1)
                            ],
                        },
                      ],
                    },
                  ] + (if nav.visible then [nav.html] else []),
                },
                { element: 'script', children: [{ html: sortScript }] },
              ],
            },
          tree:
            local style = |||
              @scope (.tree) {
                :scope {
                  font-family: monospace;
                  display: block;
                  overflow-x: auto;
                  line-height: 1.3;
                }
                ul {
                  list-style: none;
                  margin: 0;
                  padding: 0;
                }
                li {
                  white-space: pre;
                }
                a {
                  color: var(--primary-color);
                }
                a:hover {
                  text-decoration: none;
                }
                .prefix {
                  opacity: 0.4;
                  user-select: none;
                }
                .detail {
                  opacity: 0.55;
                  margin-left: 0.75em;
                  font-size: 0.85em;
                }
              }
            |||;

            local link = {
              local c = self,
              node:: error 'Link requires a node',
              html: {
                element: 'a',
                attributes: { href: c.node.link },
                children: [c.node.text],
              },
            };

            local rowsOf(nodes, indent, root) = std.flatMap(
              function(i)
                local node = nodes[i];
                local last = i == std.length(nodes) - 1;
                [{
                  node: node,
                  prefix: if root then '' else indent + (if last then '╰─ ' else '├─ '),
                }] + rowsOf(
                  std.get(node, 'children', []),
                  if root then '' else indent + (if last then '   ' else '│  '),
                  false,
                ),
              std.range(0, std.length(nodes) - 1)
            );

            local row = {
              local c = self,
              prefix:: error 'Row requires a prefix',
              item:: error 'Row requires an item',
              html: {
                element: 'li',
                children: [
                  { element: 'span', attributes: { class: 'prefix' }, children: [c.prefix] },
                  c.item,
                ],
              },
            };

            local rowList = {
              local c = self,
              rows:: error 'RowList requires rows',
              item:: error 'RowList requires an item',
              html: {
                element: 'ul',
                children: [
                  row { prefix:: r.prefix, item:: c.item { node:: r.node } }
                  for r in c.rows
                ],
              },
            };

            {
              local c = self,
              nodes:: error 'Tree requires nodes',
              item:: link,
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'section',
                  attributes: { class: 'tree card' },
                  children: [rowList { rows:: rowsOf(c.nodes, '', true), item:: c.item }],
                },
              ],
            },
          yaml:
            local yaml = {
              local c = self,

              indent(depth)::
                std.join('', std.makeArray(depth * 2, function(_) ' ')),

              scalar(v)::
                if std.type(v) == 'null' then 'null'
                else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
                else if std.type(v) == 'object' then '{}'
                else if std.type(v) == 'array' then '[]'
                else '%s' % v,

              at(links, k)::
                if std.isObject(links) && std.isString(k) then std.get(links, k, null)
                else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
                else null,

              href(target)::
                if std.isString(target) then target
                else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
                else null,

              link(target, children, style)::
                local href = c.href(target);
                if href == null then { element: 'span', attributes: { style: style }, children: children }
                else { element: 'a', attributes: { href: href, style: style }, children: children },

              key(k, target)::
                c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

              value(v, target)::
                if c.href(target) == null then c.scalar(v)
                else c.link(target, [c.scalar(v)], 'color: inherit'),

              isMultiline(v)::
                std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

              leaf:: {
                local l = self,
                prefix:: [],
                data:: error 'leaf requires data',
                target:: null,
                depth:: 0,
                html:
                  if !c.isMultiline(l.data) then
                    [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                  else
                    local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                    local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                    local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                    [{ element: 'div', children: l.prefix + [indicator] }] + [
                      { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                      for line in lines
                    ],
              },

              isLeaf(value)::
                !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

              mapLeaves(value, fn, path=[])::
                if c.isLeaf(value) then fn(path, value)
                else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
                else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

              row(key, value, links, depth, bullet)::
                if !c.isLeaf(value) then
                  [{ element: 'div', children: [
                    c.indent(depth),
                    bullet,
                    c.key(key, null),
                    ':',
                  ] }] + c.children(value, links, depth + 1)
                else
                  (c.leaf {
                     prefix:: [
                       c.indent(depth),
                       bullet,
                       c.key(key, c.at(links, 'key')),
                       ': ',
                     ],
                     data:: value,
                     target:: c.at(links, 'value'),
                     depth:: depth,
                   }).html,

              children(value, links, depth)::
                if std.type(value) == 'object' then
                  std.flatMap(
                    function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                    std.objectKeysValues(value)
                  )
                else
                  std.flatMap(
                    function(i)
                      local item = value[i];
                      local itemLinks = c.at(links, i);
                      if std.type(item) == 'object' then
                        local kvs = std.objectKeysValues(item);
                        c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                        std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                      else
                        (c.leaf {
                           prefix:: [c.indent(depth), '- '],
                           data:: item,
                           target:: c.at(itemLinks, 'value'),
                           depth:: depth,
                         }).html,
                    std.range(0, std.length(value) - 1)
                  ),
            };

            local style = |||
              .yaml {
                white-space: pre-wrap;
                word-break: break-all;
              }
              .yaml a {
                text-decoration: none;
              }
              .yaml a:hover {
                text-decoration: underline;
              }
            |||;

            {
              local c = self,
              data:: error 'Yaml requires data',
              embeddedLinks:: null,
              mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
              html: [
                { element: 'style', children: [style] },
                { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
              ],
            },
          page:
            local pageStyle = |||
              * {
                margin: 0;
                padding: 0;
              }
              :root {
                color-scheme: light dark;
                --primary-color: light-dark(#0451a5, #569cd6);
                --error-color: light-dark(#c62828, #f48771);
                --on-background-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 12%, black),
                  color-mix(in srgb, var(--primary-color) 12%, white)
                );
                --background-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 3%, white),
                  color-mix(in srgb, var(--primary-color) 8%, black)
                );
                --container-low-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 8%, white),
                  color-mix(in srgb, var(--primary-color) 15%, black)
                );
                --border-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 20%, white),
                  color-mix(in srgb, var(--primary-color) 30%, black)
                );
              }
              body {
                background-color: var(--background-color);
                color: var(--on-background-color);
                padding: 0.5em;
              }
              .card {
                display: inline-block;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.75em;
              }
              .deck {
                display: contents;
              }
              .deck:has(.breadcrumbs),
              .deck:has(.card ~ .card),
              .deck:has(.list):has(.yaml) {
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.25em;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.25em;
              }
            |||;

            local hashScript = |||
              (function () {
                if (window.hashParams) return;

                function read() {
                  return new URLSearchParams(window.location.hash.slice(1));
                }

                function serialize(p) {
                  var parts = [];
                  p.forEach(function (value, key) {
                    parts.push(value === '' ? encodeURIComponent(key) : encodeURIComponent(key) + '=' + encodeURIComponent(value));
                  });
                  return parts.join('&');
                }

                function write(p) {
                  var s = serialize(p);
                  var base = window.location.pathname + window.location.search;
                  history.replaceState(null, '', s ? base + '#' + s : base);
                }

                window.hashParams = {
                  get: function (key) {
                    return read().get(key);
                  },
                  has: function (key) {
                    return read().has(key);
                  },
                  set: function (key, value) {
                    var p = read();
                    if (value === null || value === undefined) p.delete(key);
                    else p.set(key, value);
                    write(p);
                  },
                  remove: function (key) {
                    this.set(key, null);
                  },
                };
              })();
            |||;
            local navScript = |||
              (function () {
                if (typeof HTMLElement === 'undefined') return;

                var GROUPS = [
                  { key: 'breadcrumbs', title: 'breadcrumbs' },
                  { key: 'links', title: 'links' },
                  { key: 'table', title: 'table' },
                ];

                function scrapeItems() {
                  var items = [];
                  document.querySelectorAll('.breadcrumbs a[href]').forEach(function (a) {
                    var text = a.textContent.trim();
                    if (text) items.push({ text: text, link: a.href, group: 'breadcrumbs' });
                  });
                  document.querySelectorAll('.list a[href]').forEach(function (a) {
                    var text = a.textContent.trim();
                    if (text) items.push({ text: text, link: a.href, group: 'links' });
                  });
                  document.querySelectorAll('.table tbody tr').forEach(function (tr) {
                    var a = tr.querySelector('a[href]');
                    if (!a) return;
                    var text = Array.prototype.map
                      .call(tr.querySelectorAll('td'), function (td) { return td.textContent.trim(); })
                      .filter(Boolean)
                      .join('  ');
                    if (text) items.push({ text: text, link: a.href, group: 'table' });
                  });
                  return items;
                }

                function isBoundary(ch) {
                  return ch === undefined || /[\s_\/\-.]/.test(ch);
                }

                function fuzzyScore(query, text) {
                  if (!query) return 0;
                  var q = query.toLowerCase();
                  var t = text.toLowerCase();
                  var score = 0;
                  var qi = 0;
                  var prev = -2;
                  for (var ti = 0; ti < t.length && qi < q.length; ti++) {
                    if (t[ti] === q[qi]) {
                      score += ti === prev + 1 ? 3 : 1;
                      if (isBoundary(t[ti - 1])) score += 2;
                      prev = ti;
                      qi++;
                    }
                  }
                  return qi === q.length ? score : -1;
                }

                function rank(query, items) {
                  if (!query) return items.slice();
                  var scored = [];
                  for (var i = 0; i < items.length; i++) {
                    var s = fuzzyScore(query, items[i].text);
                    if (s >= 0) scored.push({ item: items[i], score: s, index: i });
                  }
                  scored.sort(function (a, b) { return b.score - a.score || a.index - b.index; });
                  return scored.map(function (e) { return e.item; });
                }

                var template = `
                  <style>
                    :host { font-family: monospace; }
                    dialog {
                      border: 1px solid var(--border-color);
                      border-radius: 0.5em;
                      background: var(--background-color);
                      color: var(--on-background-color);
                      padding: 0;
                      width: min(90vw, 42em);
                      margin-top: 12vh;
                      box-shadow: 0 0.5em 2em rgba(0, 0, 0, 0.35);
                    }
                    dialog::backdrop { background: rgba(0, 0, 0, 0.4); }
                    input {
                      width: 100%;
                      box-sizing: border-box;
                      font: inherit;
                      padding: 0.6em 0.75em;
                      border: none;
                      border-bottom: 1px solid var(--border-color);
                      background: transparent;
                      color: inherit;
                      outline: none;
                    }
                    ul { list-style: none; margin: 0; padding: 0.25em; max-height: 50vh; overflow-y: auto; }
                    li {
                      padding: 0.35em 0.5em;
                      border-radius: 0.25em;
                      cursor: pointer;
                      white-space: nowrap;
                      overflow: hidden;
                      text-overflow: ellipsis;
                    }
                    li.selected { background: var(--container-low-color); }
                    li.empty { opacity: 0.6; cursor: default; }
                    li.group {
                      cursor: default;
                      padding: 0.5em 0.5em 0.15em;
                      opacity: 0.5;
                      font-size: 0.85em;
                      text-transform: uppercase;
                      letter-spacing: 0.05em;
                    }
                    li.group:first-child { padding-top: 0.15em; }
                  </style>
                  <dialog part="modal">
                    <input type="text" autocomplete="off" spellcheck="false" placeholder="Jump to…" />
                    <ul></ul>
                  </dialog>
                `;

                class QuickNav extends HTMLElement {
                  connectedCallback() {
                    if (!this.shadowRoot) this.attachShadow({ mode: 'open' });
                    this.shadowRoot.innerHTML = template;
                    this.modal = this.shadowRoot.querySelector('dialog');
                    this.input = this.shadowRoot.querySelector('input');
                    this.results = this.shadowRoot.querySelector('ul');
                    this.items = [];
                    this.matches = [];
                    this.itemEls = [];
                    this.selected = 0;

                    this.input.addEventListener('input', function () {
                      this.selected = 0;
                      this.render();
                    }.bind(this));

                    this.modal.addEventListener('keydown', this.onKeydown.bind(this));
                    this.modal.addEventListener('click', function (e) {
                      if (e.target === this.modal) this.closeModal();
                    }.bind(this));
                    this.modal.addEventListener('close', function () {
                      window.hashParams.remove('quick-nav');
                    });

                    if (!window.__quickNavBound) {
                      window.__quickNavBound = true;
                      document.addEventListener('keydown', function (e) {
                        if (e.key !== '/' || e.metaKey || e.ctrlKey || e.altKey) return;
                        var el = document.activeElement;
                        while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
                        var tag = el && el.tagName;
                        if (tag === 'INPUT' || tag === 'TEXTAREA' || (el && el.isContentEditable)) return;
                        var nav = document.querySelector('quick-nav');
                        if (nav && !nav.isOpen()) {
                          e.preventDefault();
                          nav.openModal();
                        }
                      }, true);
                    }

                    if (window.hashParams.has('quick-nav')) {
                      requestAnimationFrame(function () { this.openModal(); }.bind(this));
                    }
                  }

                  isOpen() {
                    return !!(this.modal && this.modal.open);
                  }

                  openModal() {
                    this.items = scrapeItems();
                    this.input.value = '';
                    this.selected = 0;
                    this.render();
                    this.modal.showModal();
                    this.input.focus();
                    window.hashParams.set('quick-nav', '');
                  }

                  closeModal() {
                    if (this.modal.open) this.modal.close();
                  }

                  onKeydown(e) {
                    if (e.key === 'ArrowDown') {
                      e.preventDefault();
                      this.move(1);
                    } else if (e.key === 'ArrowUp') {
                      e.preventDefault();
                      this.move(-1);
                    } else if (e.key === 'Enter') {
                      e.preventDefault();
                      this.choose(e.shiftKey);
                    }
                  }

                  move(delta) {
                    if (this.matches.length === 0) return;
                    this.selected = (this.selected + delta + this.matches.length) % this.matches.length;
                    this.highlight();
                  }

                  choose(keepOpen) {
                    var match = this.matches[this.selected];
                    if (!match) return;
                    window.hashParams.remove('quick-nav');
                    var url = new URL(match.link, window.location.href);
                    url.hash = keepOpen ? 'quick-nav' : '';
                    window.location.href = url.toString();
                  }

                  highlight() {
                    for (var i = 0; i < this.itemEls.length; i++) {
                      var on = i === this.selected;
                      this.itemEls[i].classList.toggle('selected', on);
                      if (on) this.itemEls[i].scrollIntoView({ block: 'nearest' });
                    }
                  }

                  render() {
                    var self = this;
                    var ranked = rank(this.input.value.trim(), this.items);
                    this.results.innerHTML = '';
                    this.matches = [];
                    this.itemEls = [];

                    GROUPS.forEach(function (group) {
                      var groupItems = ranked.filter(function (m) { return m.group === group.key; });
                      if (groupItems.length === 0) return;
                      var header = document.createElement('li');
                      header.className = 'group';
                      header.textContent = group.title;
                      self.results.appendChild(header);
                      groupItems.forEach(function (match) {
                        var index = self.matches.length;
                        self.matches.push(match);
                        var li = document.createElement('li');
                        li.textContent = match.text;
                        if (index === self.selected) li.classList.add('selected');
                        li.addEventListener('mousemove', function () {
                          self.selected = index;
                          self.highlight();
                        });
                        li.addEventListener('click', function () {
                          self.selected = index;
                          self.choose();
                        });
                        self.results.appendChild(li);
                        self.itemEls.push(li);
                      });
                    });

                    if (this.matches.length === 0) {
                      var empty = document.createElement('li');
                      empty.className = 'empty';
                      empty.textContent = 'No matches';
                      this.results.appendChild(empty);
                    }
                  }
                }

                if (!customElements.get('quick-nav')) customElements.define('quick-nav', QuickNav);
              })();
            |||;

            {
              local c = self,
              fragment:: error 'HtmlPage requires a fragment',
              breadcrumbs:: { html: [] },
              html: [
                { doctype: 'html' },
                {
                  element: 'html',
                  children: [
                    {
                      element: 'head',
                      children: [
                        { element: 'style', children: [pageStyle] },
                        { element: 'script', children: [{ html: hashScript }] },
                      ],
                    },
                    {
                      element: 'body',
                      children: [
                        { element: 'div', attributes: { class: 'deck' }, children: [c.breadcrumbs, c.fragment] },
                        { element: 'quick-nav' },
                        { element: 'script', children: [{ html: navScript }] },
                      ],
                    },
                  ],
                },
              ],
            },
          resource:
            local list =
              local style = |||
                @scope (.list) {
                  :scope {
                    font-family: monospace;
                    display: inline-flex;
                    flex-direction: column;
                    gap: 0.25em;
                  }
                  a {
                    color: var(--primary-color);
                    border-radius: 0.5em;
                  }
                  a:hover {
                    text-decoration: none;
                  }
                  a:focus {
                    outline: 2px solid var(--primary-color);
                    outline-offset: 2px;
                  }
                  ul {
                    list-style: none;
                    margin: 0;
                    padding: 0;
                  }
                  :scope.columns {
                    flex-direction: row;
                    flex-wrap: wrap;
                    align-items: flex-start;
                  }
                  .list-column {
                    display: flex;
                    flex-direction: column;
                    gap: 0.25em;
                  }
                }
              |||;

              local itemList = {
                local c = self,
                items:: error 'ItemList requires items',
                html: {
                  element: 'ul',
                  children: [
                    {
                      element: 'li',
                      children: [{
                        element: 'a',
                        attributes: { href: item.link } + (
                          if std.get(item, 'external', false)
                          then { target: '_blank', rel: 'noopener noreferrer' }
                          else {}
                        ),
                        children: [item.text],
                      }],
                    }
                    for item in c.items
                  ],
                },
              };

              local card = {
                local c = self,
                title:: null,
                items:: error 'Card requires items',
                lines:: std.length(c.items) + (if c.title == null then 0 else 1),
                html: {
                  element: 'nav',
                  attributes: { class: 'card' },
                  children:
                    (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                    + [itemList { items:: c.items }],
                },
              };

              local column = {
                local c = self,
                cards:: error 'Column requires cards',
                html: {
                  element: 'div',
                  attributes: { class: 'list-column' },
                  children: [card.html for card in c.cards],
                },
              };

              local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

              local distribute(cards, count) =
                local target = lineCount(cards) / count;
                std.foldl(
                  function(columns, card)
                    local last = columns[std.length(columns) - 1];
                    if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                    then columns + [[card]]
                    else columns[:std.length(columns) - 1] + [last + [card]],
                  cards,
                  [[]]
                );

              {
                local c = self,
                items:: error 'List requires items',
                groups:: [],
                columns:: 1,
                style:: '',
                local cards =
                  (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
                  + [card { title:: group.title, items:: group.items } for group in c.groups],
                html: [
                  { element: 'style', children: [style] },
                  {
                    element: 'aside',
                    attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                    children:
                      if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                      else [card.html for card in cards],
                  },
                ],
              };
            local yaml =
              local yaml = {
                local c = self,

                indent(depth)::
                  std.join('', std.makeArray(depth * 2, function(_) ' ')),

                scalar(v)::
                  if std.type(v) == 'null' then 'null'
                  else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
                  else if std.type(v) == 'object' then '{}'
                  else if std.type(v) == 'array' then '[]'
                  else '%s' % v,

                at(links, k)::
                  if std.isObject(links) && std.isString(k) then std.get(links, k, null)
                  else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
                  else null,

                href(target)::
                  if std.isString(target) then target
                  else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
                  else null,

                link(target, children, style)::
                  local href = c.href(target);
                  if href == null then { element: 'span', attributes: { style: style }, children: children }
                  else { element: 'a', attributes: { href: href, style: style }, children: children },

                key(k, target)::
                  c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

                value(v, target)::
                  if c.href(target) == null then c.scalar(v)
                  else c.link(target, [c.scalar(v)], 'color: inherit'),

                isMultiline(v)::
                  std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

                leaf:: {
                  local l = self,
                  prefix:: [],
                  data:: error 'leaf requires data',
                  target:: null,
                  depth:: 0,
                  html:
                    if !c.isMultiline(l.data) then
                      [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                    else
                      local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                      local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                      local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                      [{ element: 'div', children: l.prefix + [indicator] }] + [
                        { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                        for line in lines
                      ],
                },

                isLeaf(value)::
                  !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

                mapLeaves(value, fn, path=[])::
                  if c.isLeaf(value) then fn(path, value)
                  else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
                  else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

                row(key, value, links, depth, bullet)::
                  if !c.isLeaf(value) then
                    [{ element: 'div', children: [
                      c.indent(depth),
                      bullet,
                      c.key(key, null),
                      ':',
                    ] }] + c.children(value, links, depth + 1)
                  else
                    (c.leaf {
                       prefix:: [
                         c.indent(depth),
                         bullet,
                         c.key(key, c.at(links, 'key')),
                         ': ',
                       ],
                       data:: value,
                       target:: c.at(links, 'value'),
                       depth:: depth,
                     }).html,

                children(value, links, depth)::
                  if std.type(value) == 'object' then
                    std.flatMap(
                      function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                      std.objectKeysValues(value)
                    )
                  else
                    std.flatMap(
                      function(i)
                        local item = value[i];
                        local itemLinks = c.at(links, i);
                        if std.type(item) == 'object' then
                          local kvs = std.objectKeysValues(item);
                          c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                          std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                        else
                          (c.leaf {
                             prefix:: [c.indent(depth), '- '],
                             data:: item,
                             target:: c.at(itemLinks, 'value'),
                             depth:: depth,
                           }).html,
                      std.range(0, std.length(value) - 1)
                    ),
              };

              local style = |||
                .yaml {
                  white-space: pre-wrap;
                  word-break: break-all;
                }
                .yaml a {
                  text-decoration: none;
                }
                .yaml a:hover {
                  text-decoration: underline;
                }
              |||;

              {
                local c = self,
                data:: error 'Yaml requires data',
                embeddedLinks:: null,
                mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
                html: [
                  { element: 'style', children: [style] },
                  { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
                ],
              };

            local style = |||
              .resource {
                display: flex;
                flex-wrap: wrap;
                align-items: flex-start;
                gap: 0.25em;
              }
              .resource > .yaml,
              .resource > .tree {
                flex: 1 1 0;
                min-width: 0;
              }
              .resource.stacked {
                flex-direction: column;
                flex-wrap: nowrap;
              }
              .resource.stacked > .yaml,
              .resource.stacked > .tree {
                flex: none;
              }
            |||;

            {
              local c = self,
              data:: error 'Resource requires data',
              content:: yaml { data:: c.data },
              items:: [],
              groups:: [],
              columns:: 1,
              stacked:: false,
              local links =
                if std.length(c.items) > 0 || std.length(c.groups) > 0 then
                  [list { items:: c.items, groups:: c.groups, columns:: c.columns, style:: ' min-width: 8em;' }]
                else [],
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'div',
                  attributes: { class: if c.stacked then 'resource stacked' else 'resource' },
                  children: if c.stacked then [c.content] + links else links + [c.content],
                },
              ],
            },
          failure:
            local style = |||
              @scope (.failure-card) {
                :scope.card {
                  display: inline-flex;
                  flex-direction: column;
                  gap: 0.5em;
                  padding: 0.75em 1em;
                  border-color: var(--error-color);
                  font-family: monospace;
                }
                .failure-title {
                  margin: 0;
                  color: var(--error-color);
                  font-weight: bold;
                }
                .failure-message {
                  margin: 0;
                  white-space: pre-wrap;
                  overflow-wrap: anywhere;
                }
              }
            |||;

            {
              local c = self,
              failure:: error 'Failure requires failure',
              local code = std.get(c.failure, 'code', null),
              local reason = std.get(c.failure, 'reason', null),
              local message = std.get(c.failure, 'message', null),
              local title = std.join(' ', [std.toString(part) for part in [code, reason] if part != null && part != '']),
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'div',
                  attributes: { class: 'card failure-card', role: 'alert' },
                  children: [
                    { element: 'p', attributes: { class: 'failure-title' }, children: [if title == '' then 'Failure' else title] },
                  ] + (
                    if message == null || message == '' then []
                    else [{ element: 'p', attributes: { class: 'failure-message' }, children: [std.toString(message)] }]
                  ),
                },
              ],
            },
          breadcrumbs:
            local isVar(seg) = std.length(seg) > 0 && seg[0] == '$';
            local varName(seg) = std.substr(seg, 1, std.length(seg) - 1);
            local varValue(node, name) =
              if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else std.get(node, name, '');

            local style = |||
              @scope (.breadcrumbs) {
                :scope {
                  font-family: monospace;
                  display: flex;
                  flex-wrap: wrap;
                  align-items: center;
                  gap: 0.4em;
                  width: fit-content;
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.5em 0.75em;
                }
                a {
                  color: var(--primary-color);
                  text-decoration: none;
                  border-radius: 0.5em;
                }
                a:hover {
                  text-decoration: underline;
                }
                a:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                .key {
                  opacity: 0.55;
                }
                .sep {
                  opacity: 0.4;
                }
                .current {
                  color: var(--on-background-color);
                }
              }
            |||;

            local crumbInner = {
              local c = self,
              name:: null,
              value:: error 'crumbInner requires value',
              html:
                if c.name == null then [c.value]
                else [{ element: 'span', attributes: { class: 'key' }, children: [c.name + '/'] }, c.value],
            };

            {
              local c = self,
              pathTemplate:: [],
              node:: {},
              local crumbs =
                std.foldl(
                  function(acc, seg)
                    local entry =
                      if isVar(seg) then
                        local v = varName(seg);
                        local val = std.toString(varValue(c.node, v));
                        { url: acc.url + '/' + v + '/' + val, name: v, value: val }
                      else
                        { url: acc.url + '/' + seg, name: null, value: seg };
                    {
                      url: entry.url,
                      crumbs: acc.crumbs + [{ name: entry.name, value: entry.value, queryPath: entry.url }],
                    },
                  c.pathTemplate,
                  { url: '/root', crumbs: [{ name: null, value: 'root', queryPath: '/root' }] }
                ).crumbs,
              html:
                if std.length(c.pathTemplate) == 0 then []
                else [
                  { element: 'style', children: [style] },
                  {
                    element: 'nav',
                    attributes: { class: 'breadcrumbs' },
                    children: std.flattenArrays([
                      (if i > 0 then [{ element: 'span', attributes: { class: 'sep' }, children: ['›'] }] else []) +
                      [
                        if i == std.length(crumbs) - 1
                        then { element: 'span', attributes: { class: 'current' }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] }
                        else { element: 'a', attributes: { href: crumbs[i].queryPath }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] },
                      ]
                      for i in std.range(0, std.length(crumbs) - 1)
                    ]),
                  },
                ],
            },
          action:
            local controlsLib =
              local text(value) = if value == null then null else std.toString(value);

              local option = {
                local c = self,
                value:: error 'option requires a value',
                selected:: false,
                html: {
                  element: 'option',
                  attributes: { value: c.value, selected: c.selected },
                  children: [c.value],
                },
              };

              local numberControl = {
                local c = self,
                name:: error 'numberControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
                },
              };

              local textControl = {
                local c = self,
                name:: error 'textControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'text', name: c.name, value: c.value },
                },
              };

              local selectControl = {
                local c = self,
                name:: error 'selectControl requires a name',
                options:: error 'selectControl requires options',
                value:: null,
                local current = if c.value == null then '' else std.toString(c.value),
                html: {
                  element: 'select',
                  attributes: { name: c.name },
                  children: [
                    option { value:: v, selected:: v == current }
                    for v in [''] + c.options
                  ],
                },
              };

              local multiSelectControl = {
                local c = self,
                name:: error 'multiSelectControl requires a name',
                options:: error 'multiSelectControl requires options',
                value:: null,
                local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
                html: {
                  element: 'select',
                  attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                  children: [
                    option { value:: v, selected:: std.member(current, v) }
                    for v in c.options
                  ],
                },
              };

              local repeatedTextControl = {
                local c = self,
                name:: error 'repeatedTextControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                  for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
                ],
              };

              local hiddenControl = {
                local c = self,
                name:: error 'hiddenControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                  for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
                ],
              };

              local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

              local itemSpec(spec) =
                local items = std.get(spec, 'items', 'string');
                if std.isObject(items) then items else { type: items };

              local scalarTypes = ['number', 'string', 'boolean'];

              local scalarControl = {
                local c = self,
                spec:: error 'scalarControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(c.spec),
                html:
                  if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                  else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                  else (textControl { name:: c.name, value:: c.value }).html,
              };

              local arrayControl = {
                local c = self,
                spec:: error 'arrayControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(itemSpec(c.spec)),
                html:
                  if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else (repeatedTextControl { name:: c.name, value:: c.value }).html,
              };

              {
                scalarTypes: scalarTypes,
                scalarControl: scalarControl,
                arrayControl: arrayControl,
                hiddenControl: hiddenControl,
              };
            local script = |||
              function isDirty(controls) {
                return Array.prototype.some.call(controls, function (control) {
                  if (control.options) {
                    const defaultIndex = Array.prototype.findIndex.call(control.options, function (option) {
                      return option.defaultSelected;
                    });
                    return control.selectedIndex !== Math.max(defaultIndex, 0);
                  }
                  return control.value !== control.defaultValue;
                });
              }

              if (typeof HTMLElement !== 'undefined') {
                class ActionCard extends HTMLElement {
                  connectedCallback() {
                    this.update = this.update.bind(this);
                    this.addEventListener('input', this.update);
                    this.addEventListener('change', this.update);
                    window.addEventListener('pageshow', this.update);
                    this.update();
                  }

                  disconnectedCallback() {
                    window.removeEventListener('pageshow', this.update);
                  }

                  update() {
                    const apply = this.querySelector('form.apply button');
                    if (!apply) return;
                    apply.disabled = isDirty(this.querySelectorAll('form.params input, form.params select'));
                  }
                }

                if (!customElements.get('action-card')) customElements.define('action-card', ActionCard);
              }

              if (typeof module !== 'undefined' && module.exports) {
                module.exports = { isDirty };
              }
            |||;

            local style = |||
              @scope (.action) {
                :scope {
                  font-family: monospace;
                  display: inline-flex;
                  flex-direction: column;
                  align-items: flex-start;
                  gap: 0.75em;
                  padding: 0.5em;
                }
                p {
                  margin: 0;
                }
                form {
                  margin: 0;
                }
                form.params {
                  display: flex;
                  flex-direction: column;
                  gap: 0.5em;
                }
                label {
                  display: flex;
                  align-items: baseline;
                  gap: 0.75em;
                }
                input, select {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.3em 0.6em;
                }
                input:focus, select:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                .issue {
                  color: var(--error-color);
                }
                .issue.hint {
                  color: inherit;
                  opacity: 0.6;
                }
                .planned {
                  opacity: 0.6;
                }
                .buttons {
                  display: flex;
                  gap: 0.5em;
                  align-self: flex-end;
                }
                button {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.4em 1em;
                  cursor: pointer;
                }
                button:hover {
                  color: var(--primary-color);
                  border-color: var(--primary-color);
                }
                button:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                button:disabled {
                  opacity: 0.4;
                  cursor: not-allowed;
                }
                button:disabled:hover {
                  color: var(--on-background-color);
                  border-color: var(--border-color);
                }
              }
            |||;

            local paramsFormId = 'action-params';

            local planned = {
              local c = self,
              at:: error 'planned requires at',
              html: {
                element: 'p',
                attributes: { class: 'planned' },
                children: [
                  'Planned ',
                  { element: 'time', attributes: { datetime: c.at }, children: [std.strReplace(std.substr(c.at, 0, 19), 'T', ' ')] },
                ],
              },
            };

            local issue = {
              local c = self,
              message:: error 'issue requires a message',
              hint:: false,
              html: {
                element: 'p',
                attributes: { class: if c.hint then 'issue hint' else 'issue' },
                children: [c.message],
              },
            };

            local field = {
              local c = self,
              spec:: error 'field requires a spec',
              params:: {},
              initialValues:: {},
              issues:: [],
              local name = c.spec.name,
              local present = std.objectHas(c.params, name),
              local initial = std.objectHas(c.initialValues, name),
              local value = if present then c.params[name] else if initial then c.initialValues[name] else null,
              html:
                if std.member(controlsLib.scalarTypes, c.spec.type) then [{
                  element: 'label',
                  children: [
                    { element: 'span', children: [name] },
                    controlsLib.scalarControl { spec:: c.spec, value:: value },
                  ],
                }] + [
                  issue { message:: i.message, hint:: !present }
                  for i in c.issues
                  if present || !initial
                ]
                else controlsLib.hiddenControl { name:: name, value:: value },
            };

            local paramsForm = {
              local c = self,
              paramSpecs:: [],
              params:: {},
              initialValues:: {},
              issues:: [],
              html: {
                element: 'form',
                attributes: { id: paramsFormId, class: 'params', method: 'get', autocomplete: 'off' },
                children: [
                  field {
                    spec:: spec,
                    params:: c.params,
                    initialValues:: c.initialValues,
                    issues:: [i for i in c.issues if std.get(i, 'param', null) == spec.name],
                  }
                  for spec in c.paramSpecs
                ],
              },
            };

            local planButton = {
              html: {
                element: 'button',
                attributes: { type: 'submit', form: paramsFormId },
                children: ['Plan'],
              },
            };

            local applyForm = {
              local c = self,
              evaluationId:: error 'applyForm requires an evaluationId',
              label:: 'Apply',
              html: {
                element: 'form',
                attributes: { class: 'apply', method: 'post', action: '/exec' },
                children: [
                  { element: 'input', attributes: { type: 'hidden', name: 'evaluationId', value: c.evaluationId } },
                  { element: 'button', attributes: { type: 'submit' }, children: [c.label] },
                ],
              },
            };

            {
              local c = self,
              evaluationId:: error 'Action requires an evaluationId',
              evaluatedAt:: '',
              summary:: '',
              label:: 'Apply',
              paramSpecs:: [],
              params:: {},
              initialValues:: {},
              action:: null,
              local hasParams = std.length(c.paramSpecs) > 0,
              local issues = if c.action != null && std.objectHas(c.action, 'issues') then c.action.issues else [],
              local applicable = c.action != null && !std.objectHas(c.action, 'issues'),
              local paramNames = [spec.name for spec in c.paramSpecs if std.member(controlsLib.scalarTypes, spec.type)],
              local formIssues = [i for i in issues if !std.member(paramNames, std.get(i, 'param', null))],
              html: [
                { element: 'style', children: [style] },
              ] + (if hasParams then [{ element: 'script', children: [{ html: script }] }] else []) + [
                {
                  element: 'action-card',
                  attributes: { class: 'action card' },
                  children:
                    (if c.summary != '' then [{ element: 'p', children: [c.summary] }] else []) +
                    (if c.evaluatedAt != '' then [planned { at:: c.evaluatedAt }] else []) +
                    [
                      issue { message:: if std.objectHas(i, 'param') then '%s: %s' % [i.param, i.message] else i.message }
                      for i in formIssues
                    ] +
                    (if hasParams then [paramsForm { paramSpecs:: c.paramSpecs, params:: c.params, initialValues:: c.initialValues, issues:: issues }] else []) +
                    [{
                      element: 'div',
                      attributes: { class: 'buttons' },
                      children:
                        (if hasParams then [planButton] else []) +
                        (if applicable then [applyForm { evaluationId:: c.evaluationId, label:: c.label }] else []),
                    }],
                },
              ],
            },
          params:
            local controlsLib =
              local text(value) = if value == null then null else std.toString(value);

              local option = {
                local c = self,
                value:: error 'option requires a value',
                selected:: false,
                html: {
                  element: 'option',
                  attributes: { value: c.value, selected: c.selected },
                  children: [c.value],
                },
              };

              local numberControl = {
                local c = self,
                name:: error 'numberControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
                },
              };

              local textControl = {
                local c = self,
                name:: error 'textControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'text', name: c.name, value: c.value },
                },
              };

              local selectControl = {
                local c = self,
                name:: error 'selectControl requires a name',
                options:: error 'selectControl requires options',
                value:: null,
                local current = if c.value == null then '' else std.toString(c.value),
                html: {
                  element: 'select',
                  attributes: { name: c.name },
                  children: [
                    option { value:: v, selected:: v == current }
                    for v in [''] + c.options
                  ],
                },
              };

              local multiSelectControl = {
                local c = self,
                name:: error 'multiSelectControl requires a name',
                options:: error 'multiSelectControl requires options',
                value:: null,
                local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
                html: {
                  element: 'select',
                  attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                  children: [
                    option { value:: v, selected:: std.member(current, v) }
                    for v in c.options
                  ],
                },
              };

              local repeatedTextControl = {
                local c = self,
                name:: error 'repeatedTextControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                  for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
                ],
              };

              local hiddenControl = {
                local c = self,
                name:: error 'hiddenControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                  for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
                ],
              };

              local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

              local itemSpec(spec) =
                local items = std.get(spec, 'items', 'string');
                if std.isObject(items) then items else { type: items };

              local scalarTypes = ['number', 'string', 'boolean'];

              local scalarControl = {
                local c = self,
                spec:: error 'scalarControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(c.spec),
                html:
                  if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                  else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                  else (textControl { name:: c.name, value:: c.value }).html,
              };

              local arrayControl = {
                local c = self,
                spec:: error 'arrayControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(itemSpec(c.spec)),
                html:
                  if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else (repeatedTextControl { name:: c.name, value:: c.value }).html,
              };

              {
                scalarTypes: scalarTypes,
                scalarControl: scalarControl,
                arrayControl: arrayControl,
                hiddenControl: hiddenControl,
              };

            local style = |||
              @scope (.table-params) {
                :scope.card {
                  padding: 0.25em;
                }
                :scope {
                  font-family: monospace;
                }
                summary {
                  cursor: pointer;
                  color: var(--primary-color);
                  padding: 0.3em 0.4em;
                  user-select: none;
                }
                form {
                  display: flex;
                  flex-direction: column;
                  align-items: flex-start;
                  gap: 0.75em;
                  margin: 0;
                  padding: 0.3em 0.4em 0.6em;
                }
                .group {
                  display: flex;
                  flex-direction: column;
                  gap: 0.3em;
                }
                .group-title {
                  opacity: 0.6;
                }
                .fields {
                  display: flex;
                  flex-wrap: wrap;
                  align-items: flex-end;
                  gap: 0.5em 1em;
                }
                label {
                  display: flex;
                  flex-direction: column;
                  gap: 0.2em;
                }
                .values {
                  display: flex;
                  flex-direction: column;
                  gap: 0.2em;
                }
                input, select {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.3em 0.6em;
                }
                input:focus, select:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                .buttons {
                  display: flex;
                  align-items: center;
                  gap: 0.75em;
                }
                button {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.3em 1em;
                  cursor: pointer;
                }
                button:hover, button:focus {
                  color: var(--primary-color);
                  border-color: var(--primary-color);
                }
                a {
                  color: var(--primary-color);
                }
              }
            |||;

            local isSet(value) = value != null && value != '' && value != [];

            local roleOf(spec) = std.get(spec, 'role', null);

            local field = {
              local c = self,
              spec:: error 'field requires a spec',
              value:: null,
              html: {
                element: 'label',
                children: [
                  { element: 'span', children: [c.spec.name] },
                  if c.spec.type == 'array' then {
                    element: 'div',
                    attributes: { class: 'values' },
                    children: [controlsLib.arrayControl { spec:: c.spec, value:: c.value }],
                  }
                  else controlsLib.scalarControl { spec:: c.spec, value:: c.value },
                ],
              },
            };

            local group = {
              local c = self,
              title:: error 'group requires a title',
              specs:: error 'group requires specs',
              params:: {},
              html: {
                element: 'div',
                attributes: { class: 'group' },
                children: [
                  { element: 'span', attributes: { class: 'group-title' }, children: [c.title] },
                  {
                    element: 'div',
                    attributes: { class: 'fields' },
                    children: [field { spec:: spec, value:: std.get(c.params, spec.name, null) } for spec in c.specs],
                  },
                ],
              },
            };

            local clearLink = {
              local c = self,
              href:: error 'clearLink requires an href',
              html: { element: 'a', attributes: { href: c.href }, children: ['Clear'] },
            };

            {
              local c = self,
              paramSpecs:: [],
              params:: {},
              clearHref:: null,
              open:: true,
              local filterSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'filter'],
              local sortSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'sort'],
              local keptSpecs = [spec for spec in c.paramSpecs if !std.member(['filter', 'sort', 'pagination'], roleOf(spec))],
              local active = std.length([spec for spec in filterSpecs + sortSpecs if isSet(std.get(c.params, spec.name, null))]),
              local hasFilters = std.length(filterSpecs) > 0,
              local hasSort = std.length(sortSpecs) > 0,
              local title = if hasFilters && hasSort then 'Filter & sort' else if hasFilters then 'Filter' else 'Sort',
              visible:: hasFilters || hasSort,
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'details',
                  attributes: { class: 'card table-params', open: c.open || active > 0 },
                  children: [
                    { element: 'summary', children: [title + (if active > 0 then ' (%d)' % active else '')] },
                    {
                      element: 'form',
                      attributes: { method: 'get' },
                      children:
                        (if hasFilters then [group { title:: 'Filter', specs:: filterSpecs, params:: c.params }] else []) +
                        (if hasSort then [group { title:: 'Sort', specs:: sortSpecs, params:: c.params }] else []) +
                        [controlsLib.hiddenControl { name:: spec.name, value:: std.get(c.params, spec.name, null) } for spec in keptSpecs] +
                        [{
                          element: 'div',
                          attributes: { class: 'buttons' },
                          children:
                            [{ element: 'button', attributes: { type: 'submit' }, children: ['Apply'] }] +
                            (if active > 0 && c.clearHref != null then [clearLink { href:: c.clearHref }] else []),
                        }],
                    },
                  ],
                },
              ],
            },
        };
        local html = {
          manifestHtml(tree): std.native('invoke:html')('manifestHtml', [tree]),
        };

        local isNode(value) =
          std.type(value) == 'object' && std.objectHas(value, '_node') && std.objectHasAll(value, '_queryPath');

        local collectNeighbors(obj, textPrefix='', exclude=[], linkStrings=false, parent=[]) =
          std.flatMap(
            function(k)
              if std.member(exclude, k) || std.substr(k, 0, 1) == '_' then []
              else
                local value = obj[k];
                local textPath = if textPrefix == '' then k else '%s/%s' % [textPrefix, k];
                if isNode(value) then [{ link: value._queryPath, text: textPath, name:: k, parent:: parent }]
                else if std.type(value) == 'object' then collectNeighbors(value, textPath, exclude, linkStrings, parent + [k])
                else if linkStrings && std.type(value) == 'string' then [{ link: value, text: textPath, external: true, name:: k, parent:: parent }]
                else [],
            std.objectFields(obj)
          );

        local linksItems(obj) =
          local links = std.get(obj, 'links', {});
          if std.type(links) != 'object' then []
          else std.flatMap(
            function(k)
              local value = links[k];
              if isNode(value) then [{ link: value._queryPath, text: k }]
              else if std.type(value) == 'string' then [{ link: value, text: k, external: true }]
              else [],
            std.objectFields(links)
          );

        local filterItems(obj, title, items) =
          local hidden = std.get(std.get(std.get(obj, 'list', {}), 'hiddenItems', {}), title, []);
          [item for item in items if !std.member(hidden, item.text)];

        local groupByParent(prefix, items) =
          if std.all([std.length(item.parent) == 0 for item in items]) then [{ title: prefix, items: items }]
          else
            local titleOf(item) = std.join('/', [prefix] + item.parent);
            [
              { title: title, items: [item { text: item.name } for item in items if titleOf(item) == title] }
              for title in std.set([titleOf(item) for item in items])
            ];

        local linksGroups(obj) =
          local links = std.get(obj, 'links', {});
          if std.type(links) != 'object' then []
          else std.flatMap(
            function(k)
              local value = links[k];
              if std.type(value) == 'object' && !isNode(value) then [
                group
                for parent in groupByParent(k, collectNeighbors(value, linkStrings=true))
                for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
              ]
              else [],
            std.objectFields(links)
          );

        local curatedLinks(obj) =
          std.set([
            item.link
            for item in linksItems(obj) + std.flatMap(function(group) group.items, linksGroups(obj))
          ]);

        local neighborKeys(obj) = [
          k
          for k in std.objectFields(obj)
          if !std.member(['data', '_view', 'links'], k) && std.substr(k, 0, 1) != '_' && std.type(obj[k]) == 'object'
        ];

        local nodeGroupsSpec(obj) = std.get(std.get(obj, 'list', {}), 'nodeGroups', {});

        local nodeGroupedKeys(obj) =
          local spec = nodeGroupsSpec(obj);
          std.set(std.flattenArrays([spec[title] for title in std.objectFields(spec)]));

        local neighborItems(obj) =
          local curated = curatedLinks(obj);
          local grouped = nodeGroupedKeys(obj);
          filterItems(obj, '', [
            { link: obj[k]._queryPath, text: k }
            for k in neighborKeys(obj)
            if isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated) && !std.setMember(k, grouped)
          ] + linksItems(obj));

        local nodeGroups(obj) =
          local spec = nodeGroupsSpec(obj);
          local curated = curatedLinks(obj);
          [
            group
            for title in std.objectFields(spec)
            for group in [{
              title: title,
              items: filterItems(obj, title, [
                { link: obj[k]._queryPath, text: k }
                for k in spec[title]
                if std.objectHas(obj, k) && isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated)
              ]),
            }]
            if std.length(group.items) > 0
          ];

        local childGroups(obj) =
          local curated = curatedLinks(obj);
          [
            group
            for k in neighborKeys(obj)
            if !isNode(obj[k])
            for parent in groupByParent(k, [item for item in collectNeighbors(obj[k]) if !std.setMember(item.link, curated)])
            for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
            if std.length(group.items) > 0
          ];

        local orderGroups(groups, order) =
          local rank = { [order[i]]: i for i in std.range(0, std.length(order) - 1) };
          local keyed = [
            { group: groups[i], key: std.get(rank, groups[i].title, std.length(order) + i) }
            for i in std.range(0, std.length(groups) - 1)
          ];
          [entry.group for entry in std.sort(keyed, function(entry) entry.key)];

        local neighborGroups(obj) =
          local list = std.get(obj, 'list', {});
          local hidden = std.get(list, 'hiddenGroups', []);
          [
            group
            for group in orderGroups(linksGroups(obj) + childGroups(obj) + nodeGroups(obj), std.get(list, 'groupOrder', []))
            if !std.member(hidden, group.title)
          ];

        local safeGet(obj, path) =
          std.foldl(
            function(acc, k)
              if acc != null && std.isObject(acc) && std.objectHasAll(acc, k) then acc[k] else null,
            path,
            obj
          );

        local baseView = {
          local n = self,
          _view:: {
            fragment: error 'view requires a fragment',
            page: c.page {
              fragment:: n._view.fragment,
              breadcrumbs:: c.breadcrumbs { pathTemplate:: std.get($, '_pathTemplate', []), node:: $ },
            },
            html: html.manifestHtml(self.page),
          },
        };

        local listView = baseView {
          _view+:: {
            fragment: c.list {
              items:: neighborItems($),
              groups:: neighborGroups($),
              columns:: std.get(std.get($, 'list', {}), 'columns', 1),
            },
          },
        };

        local yamlView = baseView {
          _view+:: {
            fragment: c.yaml { data:: $.data },
          },
        };

        local columnValue(item, col) =
          if std.objectHasAll(col, 'value') then col.value(item) else safeGet(item, col.path);

        local isAlphanumeric(ch) =
          (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9');

        local labelWords(label) = [
          word
          for word in std.split(std.join('', [if isAlphanumeric(ch) then ch else ' ' for ch in std.stringChars(label)]), ' ')
          if word != ''
        ];

        local lowerCamelCase(label) =
          local parts = labelWords(std.toString(label));
          if std.length(parts) == 0 then ''
          else std.asciiLower(parts[0]) + std.join('', [std.asciiUpper(part[0]) + part[1:] for part in parts[1:]]);

        local columnKey(col) = std.get(col, 'key', lowerCamelCase(col.label));

        local projectItem(item, columns) = {
          [col.key]: value
          for col in columns
          for value in [columnValue(item, col)]
          if value != null
        };

        local tableView = baseView {
          data:: error 'table requires data',
          local table = std.get($, 'table', {}),
          local at = std.get(table, 'at', ['items']),
          local columns = [col { key: columnKey(col) } for col in std.get(table, 'columns', [])],
          local found = safeGet($.data, at),
          local dataItems = if std.isArray(found) then found else [],
          items: [projectItem(item, columns) for item in dataItems],
          local specs = std.get($, '_paramSpecs', []),
          local params = std.get($, '_params', {}),
          local droppedNames = [spec.name for spec in specs if std.member(['filter', 'sort', 'pagination'], std.get(spec, 'role', null))],
          local cleared = $ { _params: { [k]: params[k] for k in std.objectFields(params) if !std.member(droppedNames, k) } },
          _view+:: {
            fragment:
              c.table {
                items:: $.items,
                columns:: columns,
                rowLinks:: linkspecs.rowLinksFor($, std.get($, 'linkSpecs', []), at),
                pagination:: std.get(std.get($, 'links', {}), 'pagination', null),
                params:: c.params {
                  paramSpecs:: specs,
                  params:: params,
                  open:: std.get(std.get(table, 'params', {}), 'open', true),
                  clearHref:: if std.objectHasAll(cleared, '_queryPath') then cleared._queryPath else null,
                },
              },
          },
        };

        local treeView = baseView {
          _view+:: {
            fragment:
              local tree = std.get($, 'tree', {});
              c.resource {
                items:: neighborItems($),
                groups:: neighborGroups($),
                columns:: std.get(std.get($, 'list', {}), 'columns', 1),
                content:: c.tree {
                  nodes:: std.get(tree, 'nodes', []),
                  item:: std.get(tree, 'item', super.item),
                },
              },
          },
        };

        local resourceView = baseView {
          _view+:: {
            fragment: c.resource {
              data:: $.data,
              items:: neighborItems($),
              groups:: neighborGroups($),
              columns:: std.get(std.get($, 'list', {}), 'columns', 1),
              stacked:: std.get(std.get($, 'resource', {}), 'stacked', false),
            },
          },
        };

        local actionView = baseView {
          _view+:: {
            fragment: c.action {
              evaluationId:: std.get($, '_evaluationId', ''),
              evaluatedAt:: std.get($, '_evaluatedAt', ''),
              summary:: std.get($, '_summary', ''),
              paramSpecs:: std.get($, '_paramSpecs', []),
              params:: std.get($, '_params', {}),
              initialValues:: std.get($, '_paramInitialValues', {}),
              action:: std.get($, '_action', null),
            },
          },
        };

        local failureView = failure.withFailure {
          _view+:: {
            fragment: if $._failure != null then c.failure { failure:: $._failure } else super.fragment,
          },
        };

        local withNode = {
          view+: failureView,
          node: self.view + linkspecs.withLinkSpecs,
        };

        {
          default: { view: listView } + withNode,
          list: { view: listView, component: c.list } + withNode,
          table: { view: tableView, component: c.table } + withNode,
          tree: { view: treeView, component: c.tree } + withNode,
          yaml: { view: yamlView, component: c.yaml } + withNode,
          resource: { view: resourceView, component: c.resource } + withNode,
          action: { view: actionView, component: c.action } + withNode,
          failure: { view: failureView, component: c.failure },
          page: { component: c.page },
          breadcrumbs: { component: c.breadcrumbs },
        };
      local html = {
        manifestHtml(tree): std.native('invoke:html')('manifestHtml', [tree]),
      };
      local charts =
        local line =
          local common =
            local round(v, decimals) =
              if v == null || decimals == null then v
              else
                local factor = std.pow(10, decimals);
                std.round(v * factor) / factor;

            local siPrefixes = [
              { factor: 1e12, suffix: 'TB' },
              { factor: 1e9, suffix: 'GB' },
              { factor: 1e6, suffix: 'MB' },
              { factor: 1e3, suffix: 'KB' },
              { factor: 1, suffix: 'B' },
            ];

            local maxAbsValue(series) =
              std.foldl(
                function(acc, s) std.foldl(
                  function(acc2, point) if point[1] == null then acc2 else std.max(acc2, std.abs(point[1])),
                  s.data,
                  acc
                ),
                series,
                0
              );

            local siScale(maxAbs) =
              local matches = [p for p in siPrefixes if maxAbs >= p.factor];
              if std.length(matches) > 0 then matches[0] else siPrefixes[std.length(siPrefixes) - 1];

            local scaleSeries(series, factor, decimals) = [
              s { data: [[point[0], round(if point[1] == null then null else point[1] / factor, decimals)] for point in s.data] }
              for s in series
            ];

            {
              timeAxis: {
                type: 'time',
                axisLabel: {
                  formatter: {
                    year: '{yyyy}',
                    month: '{MMM}',
                    day: '{MMM} {d}',
                    hour: '{HH}:{mm}',
                    minute: '{HH}:{mm}',
                    second: '{HH}:{mm}:{ss}',
                    none: '{yyyy}-{MM}-{dd}',
                  },
                },
              },
              round: round,
              maxAbsValue: maxAbsValue,
              siScale: siScale,
              scaleSeries: scaleSeries,
            };

          {
            local c = self,
            title:: null,
            series:: [],
            unit:: null,
            decimals:: 2,
            timeMin:: null,
            timeMax:: null,
            option::
              local styled = [
                s { type: 'line', showSymbol: true, symbolSize: 16, itemStyle: { opacity: 0 } }
                for s in c.series
              ];
              local scale = if c.unit == 'bytes' then common.siScale(common.maxAbsValue(styled)) else { factor: 1, suffix: null };
              local allSeries = common.scaleSeries(styled, scale.factor, c.decimals);
              {
                title: { text: c.title },
                tooltip: {
                  trigger: 'axis',
                  axisPointer: { type: 'cross', z: 100, lineStyle: { color: '#888', type: 'dashed' } },
                },
                legend: {
                  data: [{ name: s.name, itemStyle: { opacity: 1 } } for s in allSeries],
                  type: 'scroll',
                  bottom: 0,
                  icon: 'roundRect',
                },
                grid: { top: 40, bottom: 40, containLabel: true },
                xAxis: common.timeAxis + std.prune({ min: c.timeMin, max: c.timeMax }),
                yAxis: { type: 'value' } + (
                  if scale.suffix != null then { axisLabel: { formatter: '{value} ' + scale.suffix } } else {}
                ),
                series: allSeries,
              },
          };
        local stateTimeline =
          local common =
            local round(v, decimals) =
              if v == null || decimals == null then v
              else
                local factor = std.pow(10, decimals);
                std.round(v * factor) / factor;

            local siPrefixes = [
              { factor: 1e12, suffix: 'TB' },
              { factor: 1e9, suffix: 'GB' },
              { factor: 1e6, suffix: 'MB' },
              { factor: 1e3, suffix: 'KB' },
              { factor: 1, suffix: 'B' },
            ];

            local maxAbsValue(series) =
              std.foldl(
                function(acc, s) std.foldl(
                  function(acc2, point) if point[1] == null then acc2 else std.max(acc2, std.abs(point[1])),
                  s.data,
                  acc
                ),
                series,
                0
              );

            local siScale(maxAbs) =
              local matches = [p for p in siPrefixes if maxAbs >= p.factor];
              if std.length(matches) > 0 then matches[0] else siPrefixes[std.length(siPrefixes) - 1];

            local scaleSeries(series, factor, decimals) = [
              s { data: [[point[0], round(if point[1] == null then null else point[1] / factor, decimals)] for point in s.data] }
              for s in series
            ];

            {
              timeAxis: {
                type: 'time',
                axisLabel: {
                  formatter: {
                    year: '{yyyy}',
                    month: '{MMM}',
                    day: '{MMM} {d}',
                    hour: '{HH}:{mm}',
                    minute: '{HH}:{mm}',
                    second: '{HH}:{mm}:{ss}',
                    none: '{yyyy}-{MM}-{dd}',
                  },
                },
              },
              round: round,
              maxAbsValue: maxAbsValue,
              siScale: siScale,
              scaleSeries: scaleSeries,
            };

          {
            local c = self,
            title:: null,
            rows:: [],
            segments:: [],
            timeMin:: null,
            timeMax:: null,
            option::
              local rowIndex = { [c.rows[i]]: i for i in std.range(0, std.length(c.rows) - 1) };
              {
                title: { text: c.title },
                tooltip: { trigger: 'item', formatter: '{b}' },
                grid: { top: 40, bottom: 40, containLabel: true },
                xAxis: common.timeAxis + std.prune({ min: c.timeMin, max: c.timeMax }),
                yAxis: { type: 'category', data: c.rows },
                series: [{
                  type: 'custom',
                  renderItem: 'stateTimeline',
                  encode: { x: [1, 2], y: 0 },
                  data: [
                    { value: [rowIndex[s.row], s.start, s.end, std.get(s, 'label', null)] }
                    + (if std.get(s, 'color', null) != null then { itemStyle: { color: s.color } } else {})
                    + (if std.get(s, 'link', null) != null then { link: s.link } else {})
                    + (local nm = if std.get(s, 'tooltip', null) != null then s.tooltip else std.get(s, 'label', null); if nm != null then { name: nm } else {})
                    for s in c.segments
                  ],
                }],
              },
          };

        {
          line: { chart: line },
          stateTimeline: { chart: stateTimeline },
        };

      local chartJs = |||
        function stateTimelineRenderItem(params, api) {
          var row = api.value(0);
          var start = api.coord([api.value(1), row]);
          var end = api.coord([api.value(2), row]);
          var height = api.size([0, 1])[1] * 0.6;
          var x = start[0];
          var y = start[1] - height / 2;
          var width = Math.max(end[0] - start[0], 1);
          var label = api.value(3);
          var children = [{
            type: 'rect',
            shape: { x: x, y: y, width: width, height: height },
            style: api.style(),
          }];
          if (label != null && label !== '' && width > String(label).length * 7 + 6) {
            children.push({
              type: 'text',
              style: {
                text: String(label),
                x: x + width / 2,
                y: start[1],
                textAlign: 'center',
                textVerticalAlign: 'middle',
                fill: '#fff',
                fontSize: 11,
              },
            });
          }
          return { type: 'group', children: children };
        }

        function withTimeRange(link) {
          var target = new URL(link, window.location.href);
          var current = new URL(window.location.href);
          ['from', 'to'].forEach(function (key) {
            var value = current.searchParams.get(key);
            if (value !== null && !target.searchParams.has(key)) target.searchParams.set(key, value);
          });
          return target.pathname + target.search + target.hash;
        }

        var RENDERERS = { stateTimeline: stateTimelineRenderItem };

        class EchartsChart extends HTMLElement {
          connectedCallback() {
            var self = this;
            if (document.readyState === 'complete') self.init();
            else window.addEventListener('load', function () { self.init(); }, { once: true });
          }

          disconnectedCallback() {
            if (this._resize) window.removeEventListener('resize', this._resize);
            if (this._chart) this._chart.dispose();
          }

          init() {
            var configEl = this.querySelector(':scope > script.echarts-config');
            if (!configEl) return;
            var config = JSON.parse(configEl.textContent);
            var option = config.option;
            var links = config.links || {};

            var dark = window.matchMedia('(prefers-color-scheme: dark)').matches;
            var chart = echarts.init(this, dark ? config.theme : null);
            this._chart = chart;

            option.tooltip = Object.assign({}, option.tooltip, { trigger: 'item' });

            option.brush = {
              xAxisIndex: 'all',
              brushStyle: {
                color: 'rgba(255, 255, 255, 0.08)',
                borderWidth: 0,
              },
            };
            option.toolbox = { show: false };

            (option.series || []).forEach(function (s) {
              if (typeof s.renderItem === 'string' && RENDERERS[s.renderItem]) {
                s.renderItem = RENDERERS[s.renderItem];
              }
            });

            chart.setOption(option);
            this._resize = function () { chart.resize(); };
            window.addEventListener('resize', this._resize);

            chart.dispatchAction({
              type: 'takeGlobalCursor',
              key: 'brush',
              brushOption: { brushType: 'lineX', brushMode: 'single' },
            });
            var pendingRange = null;
            chart.on('brushSelected', function (params) {
              var batch = params.batch && params.batch[0];
              var area = batch && batch.areas && batch.areas[0];
              pendingRange = area && area.coordRange;
            });
            chart.getZr().on('mouseup', function () {
              if (!pendingRange) return;
              var range = pendingRange;
              pendingRange = null;
              var from = new Date(Math.min(range[0], range[1])).toISOString();
              var to = new Date(Math.max(range[0], range[1])).toISOString();
              var url = new URL(window.location.href);
              url.searchParams.set('from', from);
              url.searchParams.set('to', to);
              window.location.href = url.toString();
            });

            var shiftKey = false;
            var cmdKey = false;
            var prevSelected = {};
            var suppress = false;

            var currentSelected = {};
            ((option.legend && option.legend.data) || []).forEach(function (entry) {
              currentSelected[typeof entry === 'string' ? entry : entry.name] = true;
            });
            chart.getZr().on('mousedown', function (e) {
              var ev = e.event;
              shiftKey = !!(ev && ev.shiftKey);
              cmdKey = !!(ev && (ev.ctrlKey || ev.metaKey));
              prevSelected = Object.assign({}, currentSelected);
            });
            chart.on('legendselectchanged', function (params) {
              Object.assign(currentSelected, params.selected);
              if (suppress) return;

              function revertToggle() {
                var toRestore = Object.assign({}, prevSelected);
                suppress = true;
                chart.setOption({ legend: { selected: toRestore } });
                currentSelected = Object.assign({}, toRestore);
                suppress = false;
              }

              if (shiftKey) {
                if (links[params.name]) {
                  revertToggle();
                  if (cmdKey) window.open(withTimeRange(links[params.name]), '_blank');
                  else window.location.href = withTimeRange(links[params.name]);
                } else {
                  revertToggle();
                }
                return;
              }

              if (cmdKey) {
                var names = Object.keys(prevSelected);
                var wasOnlyThisSelected = names.every(function (name) {
                  return name === params.name ? prevSelected[name] : !prevSelected[name];
                });
                var toApply = {};
                if (wasOnlyThisSelected) {
                  names.forEach(function (name) { toApply[name] = true; });
                } else {
                  names.forEach(function (name) { toApply[name] = name === params.name; });
                }
                suppress = true;
                chart.setOption({ legend: { selected: toApply } });
                currentSelected = Object.assign({}, toApply);
                suppress = false;
                return;
              }
            });

            chart.on('click', function (params) {
              if (params.componentType !== 'series' || !shiftKey) return;
              var link = (params.data && params.data.link) || links[params.seriesName];
              if (!link) return;
              link = withTimeRange(link);
              if (cmdKey) window.open(link, '_blank');
              else window.location.href = link;
            });
          }
        }

        if (!customElements.get('echarts-chart')) {
          customElements.define('echarts-chart', EchartsChart);
        }
      |||;

      local echartsSrc = 'https://cdn.jsdelivr.net/npm/echarts@5/dist/echarts.min.js';
      local echartsScript = { element: 'script', attributes: { src: echartsSrc } };
      local componentScript = { element: 'script', children: [{ html: chartJs }] };

      local baseView = {
        local n = self,
        _view:: {
          fragment: error 'view requires a fragment',
          page: a.page.component {
            fragment:: [echartsScript, componentScript, n._view.fragment],
            breadcrumbs:: a.breadcrumbs.component { pathTemplate:: std.get(n, '_pathTemplate', []), node:: n },
          },
          html: html.manifestHtml(self.page),
        },
      };

      local linkPaths(links) = {
        [k]: links[k]._queryPath
        for k in std.objectFields(links)
        if std.isObject(links[k]) && std.objectHasAll(links[k], '_queryPath')
      };

      local panelLinkPaths(node) =
        if node.type == 'panel' then node { chart: node.chart { links: linkPaths(node.chart.links) } }
        else node { children: [panelLinkPaths(child) for child in node.children] };

      local chartView = baseView {
        _view+:: {
          fragment:
            c.panel {
              child:: c.chart {
                option:: $.option,
                links:: linkPaths(std.get($, 'links', {})),
                width:: std.get($, 'width', '100%'),
                height:: std.get($, 'height', '400px'),
              },
            },
        },
      };

      local dashboardView = baseView {
        _view+:: {
          fragment:
            c.panel {
              child:: c.dashboard {
                layout:: panelLinkPaths($.tree),
                height:: std.get($, 'height', '600px'),
              },
            },
        },
      };

      {
        default: { view: chartView + a.failure.view },
        chart: { view: chartView + a.failure.view },
        dashboard: { view: dashboardView + a.failure.view },
        row(flex, children):: { type: 'row', flex: flex, children: children },
        column(flex, children):: { type: 'column', flex: flex, children: children },
        panel(flex, chart):: { type: 'panel', flex: flex, chart: chart },
      } + charts;
    local time = {
      now(): std.native('invoke:time')('now', []),
      addDuration(epochMs, spec): std.native('invoke:time')('addDuration', [epochMs, spec]),
      parse(value, layout): std.native('invoke:time')('parse', [value, layout]),
      format(epochMs, layout): std.native('invoke:time')('format', [epochMs, layout]),
    };

    function(query, timeRange)
      local defaultSeriesName(labels) =
        local name = std.get(labels, '__name__', null);
        local rest = std.join(', ', ['%s="%s"' % [k, labels[k]] for k in std.objectFields(labels) if k != '__name__']);
        if name != null && rest != '' then '%s{%s}' % [name, rest]
        else if name != null then name
        else if rest != '' then '{%s}' % rest
        else 'value';

      local dropPlaceholders(text) =
        local parts = std.split(text, '{{');
        parts[0] + std.join('', [
          local closing = std.findSubstr('}}', part);
          if std.length(closing) == 0 then '{{' + part else std.substr(part, closing[0] + 2, std.length(part) - closing[0] - 2)
          for part in parts[1:]
        ]);

      local applyLegendFormat(legendFormat, labels) =
        dropPlaceholders(std.foldl(
          function(acc, k) std.strReplace(acc, '{{%s}}' % k, labels[k]),
          std.objectFields(labels),
          legendFormat
        ));

      local seriesName(labels, legendFormat) =
        if legendFormat != null then applyLegendFormat(legendFormat, labels)
        else defaultSeriesName(labels);

      local hasPoints(series) = std.length(series.points) > 0;

      local queriedRange = {
        timeMin:: std.parseInt(self.response.from),
        timeMax:: std.parseInt(self.response.to),
      };

      local minList(l) = std.foldl(function(a, b) if b < a then b else a, l[1:], l[0]);

      local stepFor(points) =
        local ts = [p[0] for p in points];
        local deltas = [ts[j + 1] - ts[j] for j in std.range(0, std.length(ts) - 2) if ts[j + 1] > ts[j]];
        if std.length(deltas) > 0 then minList(deltas) else 60000;

      local segmentsFor(points, step) =
        local active = [p for p in points if p[1] != null && p[1] != 0];
        if std.length(active) == 0 then []
        else
          local res = std.foldl(
            function(acc, p)
              local ts = p[0];
              local v = p[1];
              if acc.cur == null then acc { cur: { start: ts, end: ts + step, value: v } }
              else if v == acc.cur.value && ts <= acc.cur.end + step * 0.5 then acc { cur: acc.cur { end: ts + step } }
              else acc { segs: acc.segs + [acc.cur], cur: { start: ts, end: ts + step, value: v } },
            active,
            { segs: [], cur: null }
          );
          res.segs + (if res.cur != null then [res.cur] else []);

      local linksFromResult(result, linkFn, legendFormat) =
        if linkFn == null then {}
        else {
          [seriesName(s.labels, legendFormat)]: linkFn(s.labels)
          for s in result.series
          if hasPoints(s) && linkFn(s.labels) != null
        };

      {
        base: a.chart.view {
          local n = self,
          datasource:: 'default',
          queries:: error 'Chart requires queries',
          _paramSpecs: timeRange.paramSpecs,
          _telemetryItems:: [
            { type: 'promql', expr: qr.expr, instant: std.get(qr, 'instant', false) }
            for qr in n.queries
          ],
          response:: query(n.datasource, n._telemetryItems, n._params.from, n._params.to),
          data: n.response,
          _view+:: {
            local baseFragment = super.fragment,
            fragment: baseFragment { child:: [(timeRange.nav { from:: n._params.from, to:: n._params.to }).html, baseFragment.child] },
          },
        },

        line: a.line.chart + queriedRange {
          local n = self,
          links: std.foldl(
            function(acc, i) acc + linksFromResult(
              n.response.results[i],
              std.get(n.queries[i], 'link', null),
              std.get(n.queries[i], 'legendFormat', null)
            ),
            std.range(0, std.length(n.queries) - 1),
            {}
          ),
          series:: std.flattenArrays([
            [
              { name: seriesName(s.labels, std.get(n.queries[i], 'legendFormat', null)), data: [[p[0], p[1]] for p in s.points] }
              for s in n.response.results[i].series
              if hasPoints(s)
            ]
            for i in std.range(0, std.length(n.queries) - 1)
          ]),
        },

        stateTimeline: a.stateTimeline.chart + queriedRange {
          local n = self,
          local render(template, labels, value) =
            if template != null then applyLegendFormat(template, labels { value: std.toString(value) }) else null,
          local linkFor(linkFn, labels) = if linkFn == null then null else linkFn(labels),
          local rawSeries = std.flattenArrays([
            [
              {
                row: if n.rowBy != null then applyLegendFormat(n.rowBy, s.labels) else seriesName(s.labels, std.get(n.queries[i], 'legendFormat', null)),
                color: if n.colorBy != null then std.get(n.colors, applyLegendFormat(n.colorBy, s.labels), null) else null,
                linkNode: linkFor(std.get(n.queries[i], 'link', null), s.labels),
                labels: s.labels,
                segments: segmentsFor(s.points, stepFor(s.points)),
              }
              for s in n.response.results[i].series
              if hasPoints(s)
            ]
            for i in std.range(0, std.length(n.queries) - 1)
          ]),
          local active = [s for s in rawSeries if std.length(s.segments) > 0],
          rowBy:: null,
          colorBy:: null,
          colors:: {},
          labelBy:: null,
          tooltip:: null,
          timeFormat:: '2006-01-02 15:04',
          rows:: std.foldl(function(acc, s) if std.member(acc, s.row) then acc else acc + [s.row], active, []),
          links: std.foldl(function(acc, s) if s.linkNode != null then acc { [s.row]: s.linkNode } else acc, active, {}),
          segments:: std.flattenArrays([
            [{
              row: s.row,
              start: seg.start,
              end: seg.end,
              color: s.color,
              label: render(n.labelBy, s.labels, seg.value),
              tooltip: render(n.tooltip, s.labels { from: time.format(seg.start, n.timeFormat), to: time.format(seg.end, n.timeFormat) }, seg.value),
              link: if s.linkNode != null then s.linkNode._queryPath else null,
            } for seg in s.segments]
            for s in active
          ]),
        },
      };
  local nodeListsDrilldownLib = function(c)
    function(params)
      local base = params.base;
      local rootNode = c.chainFields(c.root, base);
      local vars = params.vars;
      local labels = std.get(params, 'labels', vars);
      local titles = std.get(params, 'titles', [c.capitalize(v) for v in vars]);
      local metric = params.metric;
      local hidden = std.get(params, 'hidden', []);
      local n = std.length(vars);

      local pathSuffixes = [
        ['by' + c.capitalize(vars[i]), if i == n - 1 then metric else vars[n - 1] + c.capitalize(metric)]
        for i in std.range(0, n - 1)
      ] + [[metric]];

      local accs = c.accs(labels, vars);

      local placement(i) = if i == 0 then 'root' else vars[i - 1];

      local levelInputs = [
        local idx = if i == n then n - 1 else i;
        {
          placement: placement(i),
          isHidden: std.member(hidden, placement(i)),
          linksNext: i < n && !std.member(hidden, placement(i + 1)),
          isLeaf: i == n,
          label: labels[idx],
          var: vars[idx],
          title: titles[idx],
          ancestorVars: accs[i].ancestorVars,
          matchers: c.matcherClause(accs[i].matchers),
          path: base + ['$' + v for v in accs[i].ancestorVars] + ['metrics'] + pathSuffixes[i],
          nextPathSuffix:
            if i == n - 1 && std.objectHasAll(params, 'leafLink') then ['metrics', params.leafLink]
            else if i < n then ['metrics'] + pathSuffixes[i + 1]
            else null,
        }
        for i in std.range(0, n)
      ];

      [
        local ctx = params {
          groupBy:: li.label,
          matchers:: li.matchers,
          titleGroupBy:: if li.isLeaf then '' else 'by %s ' % li.title,
        };
        local override = std.get(std.get(ctx, 'levels', {}), li.placement, {});
        [li.path, ctx + override {
          queries: [
            {
              expr: $.expr % $,
              legendFormat: if std.objectHasAll($, 'legend') then $.legend else '{{%s}}' % ctx.groupBy,
              link::
                if li.linksNext then function(series)
                  c.chainFields(
                    c.chain(rootNode, [[v, $[v]] for v in li.ancestorVars] + [[li.var, series[li.label]]]),
                    li.nextPathSuffix
                  )
                else if li.isLeaf && std.objectHasAll(ctx, 'leafLink') then function(series)
                  c.chainFields(c.chain(rootNode, [[v, $[v]] for v in li.ancestorVars]), ['metrics', ctx.leafLink])
                else null,
            },
          ],
        }]
        for li in levelInputs
        if !li.isHidden
      ];
  local nodeListsEntityLib = function(c, listNode, drilldown, logsNode)
    function(params)
      local base = params.base;
      local rootNode = c.chainFields(c.root, base);
      local vars = params.vars;
      local labels = std.get(params, 'labels', vars);
      local n = std.length(vars);
      local last = n - 1;

      local accs = c.accs(labels, vars);
      local ancestorVars = accs[last].ancestorVars;
      local matchers = c.matcherClause(accs[last].matchers);

      local collectionPath = base + ['$' + v for v in ancestorVars] + [vars[last] + 's'];
      local placeholderPath = base + ['$' + v for v in ancestorVars] + ['$' + vars[last]];

      local ctx = params { groupBy:: labels[last], matchers:: matchers };

      local entityEntries =
        if std.objectHasAll(params, 'entityPath') then
          local entityPath = params.entityPath;
          [
            [placeholderPath, { links+: { entity: c.walkPath(c.root, entityPath, [$[v] for v in vars]) } }],
            [entityPath, {
              local telemetry = c.chain(rootNode, [[v, $[v]] for v in vars]),
              links+: { telemetry: telemetry } + (if std.objectHas(telemetry, 'metrics') then { metrics: telemetry.metrics } else {}),
            }],
          ]
        else [[placeholderPath]];

      local browseEntries = [
        [collectionPath, listNode {
          expr:: ctx.listExpr % $,
          label:: labels[last],
          link:: function(name)
            c.chain(rootNode, [[v, $[v]] for v in ancestorVars] + [[vars[last], name]]),
        }],
      ] + entityEntries;

      local drillDowns = std.get(params, 'drillDowns', {});
      local drillDownEntries = std.flattenArrays([
        drilldown(params + drillDowns[metric] { metric:: metric })
        for metric in std.objectFields(drillDowns)
      ]);

      local logsEntries =
        if std.objectHasAll(params, 'logs') then
          [
            [placeholderPath + ['logs', view], logsNode + params.logs[view]]
            for view in std.objectFields(params.logs)
          ] + (
            if std.objectHasAll(params, 'entityPath') then
              [[params.entityPath, { links+: { logs: c.chain(rootNode, [[v, $[v]] for v in vars]).logs } }]]
            else []
          )
        else [];

      browseEntries + logsEntries + drillDownEntries;
  local nodeListsEntitiesLib = function(entity)
    function(specs)
      std.flattenArrays([entity(spec) for spec in specs]);
  local nodesListLib =
    local a =
      local failure =
        local isFailure(value) = std.isObject(value) && std.objectHas(value, '_failure');

        {
          isFailure: isFailure,
          withFailure: {
            _failure:: if isFailure(std.get(self, 'response')) then self.response._failure else null,
          },
        };
      local linkspecs =
        local url(u) = std.native('invoke:url')('format', [u]);

        local walk(current, remaining) =
          if std.length(remaining) == 0 then
            if std.type(current) == 'array' then current else [current]
          else
            local next =
              if std.type(current) == 'object' then std.get(current, remaining[0], null)
              else null;
            if next == null then []
            else if std.type(next) == 'array' then
              std.flatMap(function(item) walk(item, remaining[1:]), next)
            else
              walk(next, remaining[1:]);

        local itemPath(item, path) =
          std.foldl(
            function(acc, seg) if std.type(acc) == 'object' then std.get(acc, seg, null) else null,
            path,
            item
          );

        local keyLabels(keySegs, item) = [
          if std.objectHas(seg, 'const') then seg.const else std.toString(itemPath(item, seg.path))
          for seg in keySegs
        ];

        local nestEntries(entries, depth) =
          local nestGroup(group) =
            local ending = [e for e in group if std.length(e.labels) == depth + 1];
            local deeper = [e for e in group if std.length(e.labels) > depth + 1];
            if std.length(deeper) == 0 then ending[std.length(ending) - 1].value
            else if std.length(ending) == 0 then nestEntries(deeper, depth + 1)
            else ending[std.length(ending) - 1].value + nestEntries(deeper, depth + 1);
          local sorted = std.sort(entries, function(e) e.labels[depth]);
          local n = std.length(sorted);
          local starts = [i for i in std.range(0, n - 1) if i == 0 || sorted[i].labels[depth] != sorted[i - 1].labels[depth]];
          local bounds = starts + [n];
          {
            [sorted[bounds[j]].labels[depth]]: nestGroup(sorted[bounds[j]:bounds[j + 1]])
            for j in std.range(0, std.length(starts) - 1)
          };

        local splitPrefix(valueSegs) =
          if std.length(valueSegs) == 0 then { prefix: [], suffix: [] }
          else if std.objectHas(valueSegs[0], 'param') || std.objectHas(valueSegs[0], 'path') then { prefix: [], suffix: valueSegs }
          else
            local rest = splitPrefix(valueSegs[1:]);
            { prefix: [valueSegs[0]] + rest.prefix, suffix: rest.suffix };

        local originValue(node, name) =
          if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else node[name];

        local resolveBase(root, node, prefixSegs) =
          std.foldl(
            function(acc, seg)
              if std.objectHas(seg, 'const') then acc[seg.const]
              else acc[seg.origin](std.toString(originValue(node, seg.origin))),
            prefixSegs,
            root
          );

        local resolveKey(spec, item) =
          if std.type(spec) == 'string' then spec
          else
            local raw = itemPath(item, spec.path);
            if std.objectHas(spec, 'transform') then spec.transform(raw) else raw;

        local resolveFromBase(base, item, suffixSegs) =
          std.foldl(
            function(acc, seg)
              if std.objectHas(seg, 'param') then
                acc[resolveKey(seg.param, item)](std.toString(itemPath(item, seg.path)))
              else if std.objectHas(seg, 'const') then
                acc[seg.const]
              else
                acc[resolveKey(seg, item)],
            suffixSegs,
            base
          );

        local resolvable(item, valueSegs) =
          std.all(
            [itemPath(item, seg.path) != null for seg in valueSegs if std.objectHas(seg, 'path')] +
            [
              itemPath(item, seg.param.path) != null
              for seg in valueSegs
              if std.objectHas(seg, 'param') && std.type(seg.param) == 'object'
            ]
          );

        local resolveLiteralSegment(node, item, seg) =
          if std.objectHas(seg, 'const') then seg.const
          else if std.objectHas(seg, 'origin') then std.toString(originValue(node, seg.origin))
          else resolveKey(seg, item);

        local resolveLiteralSegments(node, item, segs) =
          std.foldl(function(acc, seg) acc + resolveLiteralSegment(node, item, seg), segs, '');

        local resolveUrl(node, item, literal) =
          local query = std.get(literal, 'query', {});
          url({
            scheme: std.get(literal, 'scheme', null),
            host: resolveLiteralSegments(node, item, std.get(literal, 'host', [])),
            path: [resolveLiteralSegment(node, item, seg) for seg in std.get(literal, 'path', [])],
            params: { [k]: resolveLiteralSegments(node, item, query[k]) for k in std.objectFields(query) },
          });

        local urlSegments(literal) =
          std.get(literal, 'host', []) + std.get(literal, 'path', [])
          + std.flattenArrays([literal.query[k] for k in std.objectFields(std.get(literal, 'query', {}))]);

        local specEntries(node, spec, root) =
          if std.type(spec.value) == 'object' then
            local segs = urlSegments(spec.value);
            [
              if resolvable(item, segs)
              then { labels: keyLabels(spec.keys, item), value: resolveUrl(node, item, spec.value) }
              else null
              for item in walk(node.data, spec.at)
            ]
          else
            local split = splitPrefix(spec.value);
            local base = resolveBase(root, node, split.prefix);
            [
              if resolvable(item, spec.value)
              then { labels: keyLabels(spec.keys, item), value: resolveFromBase(base, item, split.suffix) }
              else null
              for item in walk(node.data, spec.at)
            ];

        local linksFromEntries(entriesPerSpec) =
          local entries = [e for entries in entriesPerSpec for e in entries if e != null];
          if std.length(entries) == 0 then {} else nestEntries(entries, 0);

        local buildLinks(node, specs, root=import 'root') =
          linksFromEntries([specEntries(node, spec, root) for spec in specs]);

        local rowLinksFor(node, specs, at) =
          local matches = [i for i in std.range(0, std.length(specs) - 1) if specs[i].at == at];
          if std.length(matches) == 0 then []
          else
            local entries =
              if std.objectHasAll(node, '_linkEntries') then node._linkEntries[matches[0]]
              else specEntries(node, specs[matches[0]], import 'root');
            [if e == null then null else e.value for e in entries];

        {
          buildLinks: buildLinks,
          rowLinksFor: rowLinksFor,
          withLinkSpecs: {
            linkSpecs:: [],
            _linkEntries:: [specEntries(self, spec, import 'root') for spec in self.linkSpecs],
            links: linksFromEntries(self._linkEntries),
          },
        };
      local c = {
        list:
          local style = |||
            @scope (.list) {
              :scope {
                font-family: monospace;
                display: inline-flex;
                flex-direction: column;
                gap: 0.25em;
              }
              a {
                color: var(--primary-color);
                border-radius: 0.5em;
              }
              a:hover {
                text-decoration: none;
              }
              a:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              ul {
                list-style: none;
                margin: 0;
                padding: 0;
              }
              :scope.columns {
                flex-direction: row;
                flex-wrap: wrap;
                align-items: flex-start;
              }
              .list-column {
                display: flex;
                flex-direction: column;
                gap: 0.25em;
              }
            }
          |||;

          local itemList = {
            local c = self,
            items:: error 'ItemList requires items',
            html: {
              element: 'ul',
              children: [
                {
                  element: 'li',
                  children: [{
                    element: 'a',
                    attributes: { href: item.link } + (
                      if std.get(item, 'external', false)
                      then { target: '_blank', rel: 'noopener noreferrer' }
                      else {}
                    ),
                    children: [item.text],
                  }],
                }
                for item in c.items
              ],
            },
          };

          local card = {
            local c = self,
            title:: null,
            items:: error 'Card requires items',
            lines:: std.length(c.items) + (if c.title == null then 0 else 1),
            html: {
              element: 'nav',
              attributes: { class: 'card' },
              children:
                (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                + [itemList { items:: c.items }],
            },
          };

          local column = {
            local c = self,
            cards:: error 'Column requires cards',
            html: {
              element: 'div',
              attributes: { class: 'list-column' },
              children: [card.html for card in c.cards],
            },
          };

          local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

          local distribute(cards, count) =
            local target = lineCount(cards) / count;
            std.foldl(
              function(columns, card)
                local last = columns[std.length(columns) - 1];
                if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                then columns + [[card]]
                else columns[:std.length(columns) - 1] + [last + [card]],
              cards,
              [[]]
            );

          {
            local c = self,
            items:: error 'List requires items',
            groups:: [],
            columns:: 1,
            style:: '',
            local cards =
              (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
              + [card { title:: group.title, items:: group.items } for group in c.groups],
            html: [
              { element: 'style', children: [style] },
              {
                element: 'aside',
                attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                children:
                  if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                  else [card.html for card in cards],
              },
            ],
          },
        table:
          local style = |||
            @scope (.table-card) {
              :scope.card {
                padding: 0.25em;
              }
              :scope {
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.5em;
              }
            }
            @scope (.table) {
              :scope {
                border-collapse: separate;
                border-spacing: 0;
                font-family: monospace;
              }
              th {
                color: var(--primary-color);
                font-weight: bold;
                padding: 0.3em 0.4em;
                cursor: pointer;
                user-select: none;
                white-space: nowrap;
              }
              th:hover {
                text-decoration: underline;
              }
              th.sort-asc::after {
                content: ' ↑';
              }
              th.sort-desc::after {
                content: ' ↓';
              }
              td {
                padding: 0;
                border-top: 2px solid transparent;
                border-bottom: 2px solid transparent;
              }
              td:first-child {
                border-left: 2px solid transparent;
              }
              td:last-child {
                border-right: 2px solid transparent;
              }
              td > * {
                display: block;
                box-sizing: border-box;
                height: 100%;
                padding: 0.3em 0.4em;
              }
              td > a {
                text-decoration: none;
                color: var(--on-background-color);
              }
              tbody tr:has(a):hover {
                background-color: var(--container-low-color);
              }
              tbody tr:has(a:focus) td {
                background-color: var(--container-low-color);
                border-color: var(--primary-color);
              }
              tbody tr:has(a:focus) td:first-child {
                border-radius: 0.8em 0 0 0.8em;
              }
              tbody tr:has(a:focus) td:last-child {
                border-radius: 0 0.8em 0.8em 0;
              }
              td > a:focus {
                outline: none;
              }
              td.empty {
                text-align: center;
                opacity: 0.6;
              }
            }
            @scope (.table-pagination) {
              :scope {
                display: flex;
                align-items: stretch;
                width: fit-content;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                overflow: hidden;
                background: var(--container-low-color);
                font-family: monospace;
              }
              a, span.disabled {
                display: flex;
                align-items: center;
                justify-content: center;
                line-height: 1;
                width: 2.6rem;
                height: 2.6rem;
                font-size: 1.4em;
                border-right: 1px solid var(--border-color);
                text-decoration: none;
                color: var(--on-background-color);
              }
              a:last-child, span.disabled:last-child {
                border-right: none;
              }
              a:hover {
                background-color: var(--background-color);
              }
              span.disabled {
                opacity: 0.4;
              }
            }
          |||;

          local sortScript = |||
            (function () {
              if (window.__tableSortBound) return;
              window.__tableSortBound = true;

              var observer = null;

              function headers(table) {
                return Array.prototype.slice.call(table.querySelectorAll('thead th'));
              }

              function cellText(row, i) {
                var td = row.children[i];
                return td ? td.textContent.trim() : '';
              }

              function compare(a, b) {
                var na = Number(a);
                var nb = Number(b);
                if (a !== '' && b !== '' && !isNaN(na) && !isNaN(nb)) return na - nb;
                return a.localeCompare(b);
              }

              function apply(table) {
                var ths = headers(table);
                ths.forEach(function (th) { th.classList.remove('sort-asc', 'sort-desc'); });
                var tbody = table.querySelector('tbody');
                if (!tbody || tbody.querySelector('td.empty')) return;
                var rows = Array.prototype.slice.call(tbody.querySelectorAll('tr'));
                rows.forEach(function (r, idx) { if (r.dataset.order === undefined) r.dataset.order = String(idx); });
                var key = window.hashParams.get('sort');
                var desc = window.hashParams.get('dir') === 'desc';
                var i = -1;
                ths.forEach(function (th, idx) { if (th.dataset.col === key) i = idx; });
                if (i >= 0) ths[i].classList.add(desc ? 'sort-desc' : 'sort-asc');
                rows.sort(function (a, b) {
                  if (i < 0) return Number(a.dataset.order) - Number(b.dataset.order);
                  var r = compare(cellText(a, i), cellText(b, i));
                  return desc ? -r : r;
                });
                rows.forEach(function (r) { tbody.appendChild(r); });
              }

              function applyAll() {
                if (observer) observer.disconnect();
                document.querySelectorAll('table.table').forEach(apply);
                if (observer) {
                  var target = document.getElementById('node') || document.body;
                  if (target) observer.observe(target, { childList: true, subtree: true });
                }
              }

              document.addEventListener('click', function (e) {
                var th = e.target.closest ? e.target.closest('th') : null;
                if (!th || !th.dataset.col) return;
                var table = th.closest('table.table');
                if (!table) return;
                var key = th.dataset.col;
                var curKey = window.hashParams.get('sort');
                var curDesc = window.hashParams.get('dir') === 'desc';
                if (curKey !== key) {
                  window.hashParams.set('sort', key);
                  window.hashParams.remove('dir');
                } else if (!curDesc) {
                  window.hashParams.set('dir', 'desc');
                } else {
                  window.hashParams.remove('sort');
                  window.hashParams.remove('dir');
                }
                applyAll();
              });

              function init() {
                observer = new MutationObserver(applyAll);
                applyAll();
              }

              if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
              else init();
            })();
          |||;

          local slug(label) = std.asciiLower(std.strReplace(std.toString(label), ' ', '-'));

          local cellText(item, col) =
            local val = std.get(item, col.key, null);
            if val == null then '' else std.toString(val);

          local rowHref(target) =
            if std.type(target) == 'object' && std.objectHasAll(target, '_queryPath')
            then target._queryPath
            else null;

          local cell = {
            local c = self,
            item:: error 'Cell requires item',
            col:: error 'Cell requires col',
            href:: null,
            first:: true,
            local text = cellText(c.item, c.col),
            html:
              if c.href == null then
                { element: 'span', children: [text] }
              else
                { element: 'a', attributes: { href: c.href } + (if c.first then {} else { tabindex: '-1' }), children: [text] },
          };

          local emptyRow = {
            local c = self,
            columnCount:: error 'EmptyRow requires columnCount',
            html: {
              element: 'tr',
              children: [{
                element: 'td',
                attributes: { class: 'empty', colspan: std.max(1, c.columnCount) },
                children: [{ element: 'span', children: ['No items'] }],
              }],
            },
          };

          local navLink = {
            local c = self,
            icon:: error 'NavLink requires icon',
            title:: error 'NavLink requires title',
            href:: null,
            html:
              if c.href == null then
                { element: 'span', attributes: { class: 'disabled', title: c.title }, children: [c.icon] }
              else
                { element: 'a', attributes: { href: c.href, title: c.title }, children: [c.icon] },
          };

          local paginationDirections = [
            { key: 'first', icon: '«', title: 'First page' },
            { key: 'prev', icon: '‹', title: 'Previous page' },
            { key: 'next', icon: '›', title: 'Next page' },
            { key: 'last', icon: '»', title: 'Last page' },
          ];

          local paginationNav = {
            local c = self,
            pagination:: null,
            local links = if c.pagination == null then {} else c.pagination,
            visible:: std.length(std.objectFields(links)) > 0,
            html: {
              element: 'div',
              attributes: { class: 'table-pagination' },
              children: [
                local target = std.get(links, dir.key, null);
                (navLink {
                   icon:: dir.icon,
                   title:: dir.title,
                   href:: if target == null then null else target._queryPath,
                 }).html
                for dir in paginationDirections
              ],
            },
          };

          {
            local c = self,
            items:: error 'Table requires items',
            columns:: [],
            rowLinks:: [],
            pagination:: null,
            params:: null,
            local rows = if std.isArray(c.items) then c.items else [],
            local nav = paginationNav { pagination:: c.pagination },
            html: [
              { element: 'style', children: [style] },
            ] + (if c.params != null && c.params.visible then [c.params] else []) + [
              {
                element: 'div',
                attributes: { class: 'card table-card' },
                children: [
                  {
                    element: 'table',
                    attributes: { class: 'table' },
                    children: [
                      {
                        element: 'thead',
                        children: [{
                          element: 'tr',
                          children: [
                            { element: 'th', attributes: { 'data-col': slug(col.label) }, children: [col.label] }
                            for col in c.columns
                          ],
                        }],
                      },
                      {
                        element: 'tbody',
                        children:
                          if std.length(rows) == 0 then [emptyRow { columnCount:: std.length(c.columns) }]
                          else [
                            local item = rows[r];
                            local href = rowHref(if r < std.length(c.rowLinks) then c.rowLinks[r] else null);
                            {
                              element: 'tr',
                              children: [
                                { element: 'td', children: [cell { item:: item, col:: c.columns[i], href:: href, first:: i == 0 }] }
                                for i in std.range(0, std.length(c.columns) - 1)
                              ],
                            }
                            for r in std.range(0, std.length(rows) - 1)
                          ],
                      },
                    ],
                  },
                ] + (if nav.visible then [nav.html] else []),
              },
              { element: 'script', children: [{ html: sortScript }] },
            ],
          },
        tree:
          local style = |||
            @scope (.tree) {
              :scope {
                font-family: monospace;
                display: block;
                overflow-x: auto;
                line-height: 1.3;
              }
              ul {
                list-style: none;
                margin: 0;
                padding: 0;
              }
              li {
                white-space: pre;
              }
              a {
                color: var(--primary-color);
              }
              a:hover {
                text-decoration: none;
              }
              .prefix {
                opacity: 0.4;
                user-select: none;
              }
              .detail {
                opacity: 0.55;
                margin-left: 0.75em;
                font-size: 0.85em;
              }
            }
          |||;

          local link = {
            local c = self,
            node:: error 'Link requires a node',
            html: {
              element: 'a',
              attributes: { href: c.node.link },
              children: [c.node.text],
            },
          };

          local rowsOf(nodes, indent, root) = std.flatMap(
            function(i)
              local node = nodes[i];
              local last = i == std.length(nodes) - 1;
              [{
                node: node,
                prefix: if root then '' else indent + (if last then '╰─ ' else '├─ '),
              }] + rowsOf(
                std.get(node, 'children', []),
                if root then '' else indent + (if last then '   ' else '│  '),
                false,
              ),
            std.range(0, std.length(nodes) - 1)
          );

          local row = {
            local c = self,
            prefix:: error 'Row requires a prefix',
            item:: error 'Row requires an item',
            html: {
              element: 'li',
              children: [
                { element: 'span', attributes: { class: 'prefix' }, children: [c.prefix] },
                c.item,
              ],
            },
          };

          local rowList = {
            local c = self,
            rows:: error 'RowList requires rows',
            item:: error 'RowList requires an item',
            html: {
              element: 'ul',
              children: [
                row { prefix:: r.prefix, item:: c.item { node:: r.node } }
                for r in c.rows
              ],
            },
          };

          {
            local c = self,
            nodes:: error 'Tree requires nodes',
            item:: link,
            html: [
              { element: 'style', children: [style] },
              {
                element: 'section',
                attributes: { class: 'tree card' },
                children: [rowList { rows:: rowsOf(c.nodes, '', true), item:: c.item }],
              },
            ],
          },
        yaml:
          local yaml = {
            local c = self,

            indent(depth)::
              std.join('', std.makeArray(depth * 2, function(_) ' ')),

            scalar(v)::
              if std.type(v) == 'null' then 'null'
              else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
              else if std.type(v) == 'object' then '{}'
              else if std.type(v) == 'array' then '[]'
              else '%s' % v,

            at(links, k)::
              if std.isObject(links) && std.isString(k) then std.get(links, k, null)
              else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
              else null,

            href(target)::
              if std.isString(target) then target
              else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
              else null,

            link(target, children, style)::
              local href = c.href(target);
              if href == null then { element: 'span', attributes: { style: style }, children: children }
              else { element: 'a', attributes: { href: href, style: style }, children: children },

            key(k, target)::
              c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

            value(v, target)::
              if c.href(target) == null then c.scalar(v)
              else c.link(target, [c.scalar(v)], 'color: inherit'),

            isMultiline(v)::
              std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

            leaf:: {
              local l = self,
              prefix:: [],
              data:: error 'leaf requires data',
              target:: null,
              depth:: 0,
              html:
                if !c.isMultiline(l.data) then
                  [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                else
                  local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                  local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                  local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                  [{ element: 'div', children: l.prefix + [indicator] }] + [
                    { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                    for line in lines
                  ],
            },

            isLeaf(value)::
              !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

            mapLeaves(value, fn, path=[])::
              if c.isLeaf(value) then fn(path, value)
              else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
              else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

            row(key, value, links, depth, bullet)::
              if !c.isLeaf(value) then
                [{ element: 'div', children: [
                  c.indent(depth),
                  bullet,
                  c.key(key, null),
                  ':',
                ] }] + c.children(value, links, depth + 1)
              else
                (c.leaf {
                   prefix:: [
                     c.indent(depth),
                     bullet,
                     c.key(key, c.at(links, 'key')),
                     ': ',
                   ],
                   data:: value,
                   target:: c.at(links, 'value'),
                   depth:: depth,
                 }).html,

            children(value, links, depth)::
              if std.type(value) == 'object' then
                std.flatMap(
                  function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                  std.objectKeysValues(value)
                )
              else
                std.flatMap(
                  function(i)
                    local item = value[i];
                    local itemLinks = c.at(links, i);
                    if std.type(item) == 'object' then
                      local kvs = std.objectKeysValues(item);
                      c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                      std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                    else
                      (c.leaf {
                         prefix:: [c.indent(depth), '- '],
                         data:: item,
                         target:: c.at(itemLinks, 'value'),
                         depth:: depth,
                       }).html,
                  std.range(0, std.length(value) - 1)
                ),
          };

          local style = |||
            .yaml {
              white-space: pre-wrap;
              word-break: break-all;
            }
            .yaml a {
              text-decoration: none;
            }
            .yaml a:hover {
              text-decoration: underline;
            }
          |||;

          {
            local c = self,
            data:: error 'Yaml requires data',
            embeddedLinks:: null,
            mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
            html: [
              { element: 'style', children: [style] },
              { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
            ],
          },
        page:
          local pageStyle = |||
            * {
              margin: 0;
              padding: 0;
            }
            :root {
              color-scheme: light dark;
              --primary-color: light-dark(#0451a5, #569cd6);
              --error-color: light-dark(#c62828, #f48771);
              --on-background-color: light-dark(
                color-mix(in srgb, var(--primary-color) 12%, black),
                color-mix(in srgb, var(--primary-color) 12%, white)
              );
              --background-color: light-dark(
                color-mix(in srgb, var(--primary-color) 3%, white),
                color-mix(in srgb, var(--primary-color) 8%, black)
              );
              --container-low-color: light-dark(
                color-mix(in srgb, var(--primary-color) 8%, white),
                color-mix(in srgb, var(--primary-color) 15%, black)
              );
              --border-color: light-dark(
                color-mix(in srgb, var(--primary-color) 20%, white),
                color-mix(in srgb, var(--primary-color) 30%, black)
              );
            }
            body {
              background-color: var(--background-color);
              color: var(--on-background-color);
              padding: 0.5em;
            }
            .card {
              display: inline-block;
              border: 1px solid var(--border-color);
              border-radius: 0.5em;
              padding: 0.75em;
            }
            .deck {
              display: contents;
            }
            .deck:has(.breadcrumbs),
            .deck:has(.card ~ .card),
            .deck:has(.list):has(.yaml) {
              display: inline-flex;
              flex-direction: column;
              align-items: flex-start;
              gap: 0.25em;
              border: 1px solid var(--border-color);
              border-radius: 0.5em;
              padding: 0.25em;
            }
          |||;

          local hashScript = |||
            (function () {
              if (window.hashParams) return;

              function read() {
                return new URLSearchParams(window.location.hash.slice(1));
              }

              function serialize(p) {
                var parts = [];
                p.forEach(function (value, key) {
                  parts.push(value === '' ? encodeURIComponent(key) : encodeURIComponent(key) + '=' + encodeURIComponent(value));
                });
                return parts.join('&');
              }

              function write(p) {
                var s = serialize(p);
                var base = window.location.pathname + window.location.search;
                history.replaceState(null, '', s ? base + '#' + s : base);
              }

              window.hashParams = {
                get: function (key) {
                  return read().get(key);
                },
                has: function (key) {
                  return read().has(key);
                },
                set: function (key, value) {
                  var p = read();
                  if (value === null || value === undefined) p.delete(key);
                  else p.set(key, value);
                  write(p);
                },
                remove: function (key) {
                  this.set(key, null);
                },
              };
            })();
          |||;
          local navScript = |||
            (function () {
              if (typeof HTMLElement === 'undefined') return;

              var GROUPS = [
                { key: 'breadcrumbs', title: 'breadcrumbs' },
                { key: 'links', title: 'links' },
                { key: 'table', title: 'table' },
              ];

              function scrapeItems() {
                var items = [];
                document.querySelectorAll('.breadcrumbs a[href]').forEach(function (a) {
                  var text = a.textContent.trim();
                  if (text) items.push({ text: text, link: a.href, group: 'breadcrumbs' });
                });
                document.querySelectorAll('.list a[href]').forEach(function (a) {
                  var text = a.textContent.trim();
                  if (text) items.push({ text: text, link: a.href, group: 'links' });
                });
                document.querySelectorAll('.table tbody tr').forEach(function (tr) {
                  var a = tr.querySelector('a[href]');
                  if (!a) return;
                  var text = Array.prototype.map
                    .call(tr.querySelectorAll('td'), function (td) { return td.textContent.trim(); })
                    .filter(Boolean)
                    .join('  ');
                  if (text) items.push({ text: text, link: a.href, group: 'table' });
                });
                return items;
              }

              function isBoundary(ch) {
                return ch === undefined || /[\s_\/\-.]/.test(ch);
              }

              function fuzzyScore(query, text) {
                if (!query) return 0;
                var q = query.toLowerCase();
                var t = text.toLowerCase();
                var score = 0;
                var qi = 0;
                var prev = -2;
                for (var ti = 0; ti < t.length && qi < q.length; ti++) {
                  if (t[ti] === q[qi]) {
                    score += ti === prev + 1 ? 3 : 1;
                    if (isBoundary(t[ti - 1])) score += 2;
                    prev = ti;
                    qi++;
                  }
                }
                return qi === q.length ? score : -1;
              }

              function rank(query, items) {
                if (!query) return items.slice();
                var scored = [];
                for (var i = 0; i < items.length; i++) {
                  var s = fuzzyScore(query, items[i].text);
                  if (s >= 0) scored.push({ item: items[i], score: s, index: i });
                }
                scored.sort(function (a, b) { return b.score - a.score || a.index - b.index; });
                return scored.map(function (e) { return e.item; });
              }

              var template = `
                <style>
                  :host { font-family: monospace; }
                  dialog {
                    border: 1px solid var(--border-color);
                    border-radius: 0.5em;
                    background: var(--background-color);
                    color: var(--on-background-color);
                    padding: 0;
                    width: min(90vw, 42em);
                    margin-top: 12vh;
                    box-shadow: 0 0.5em 2em rgba(0, 0, 0, 0.35);
                  }
                  dialog::backdrop { background: rgba(0, 0, 0, 0.4); }
                  input {
                    width: 100%;
                    box-sizing: border-box;
                    font: inherit;
                    padding: 0.6em 0.75em;
                    border: none;
                    border-bottom: 1px solid var(--border-color);
                    background: transparent;
                    color: inherit;
                    outline: none;
                  }
                  ul { list-style: none; margin: 0; padding: 0.25em; max-height: 50vh; overflow-y: auto; }
                  li {
                    padding: 0.35em 0.5em;
                    border-radius: 0.25em;
                    cursor: pointer;
                    white-space: nowrap;
                    overflow: hidden;
                    text-overflow: ellipsis;
                  }
                  li.selected { background: var(--container-low-color); }
                  li.empty { opacity: 0.6; cursor: default; }
                  li.group {
                    cursor: default;
                    padding: 0.5em 0.5em 0.15em;
                    opacity: 0.5;
                    font-size: 0.85em;
                    text-transform: uppercase;
                    letter-spacing: 0.05em;
                  }
                  li.group:first-child { padding-top: 0.15em; }
                </style>
                <dialog part="modal">
                  <input type="text" autocomplete="off" spellcheck="false" placeholder="Jump to…" />
                  <ul></ul>
                </dialog>
              `;

              class QuickNav extends HTMLElement {
                connectedCallback() {
                  if (!this.shadowRoot) this.attachShadow({ mode: 'open' });
                  this.shadowRoot.innerHTML = template;
                  this.modal = this.shadowRoot.querySelector('dialog');
                  this.input = this.shadowRoot.querySelector('input');
                  this.results = this.shadowRoot.querySelector('ul');
                  this.items = [];
                  this.matches = [];
                  this.itemEls = [];
                  this.selected = 0;

                  this.input.addEventListener('input', function () {
                    this.selected = 0;
                    this.render();
                  }.bind(this));

                  this.modal.addEventListener('keydown', this.onKeydown.bind(this));
                  this.modal.addEventListener('click', function (e) {
                    if (e.target === this.modal) this.closeModal();
                  }.bind(this));
                  this.modal.addEventListener('close', function () {
                    window.hashParams.remove('quick-nav');
                  });

                  if (!window.__quickNavBound) {
                    window.__quickNavBound = true;
                    document.addEventListener('keydown', function (e) {
                      if (e.key !== '/' || e.metaKey || e.ctrlKey || e.altKey) return;
                      var el = document.activeElement;
                      while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
                      var tag = el && el.tagName;
                      if (tag === 'INPUT' || tag === 'TEXTAREA' || (el && el.isContentEditable)) return;
                      var nav = document.querySelector('quick-nav');
                      if (nav && !nav.isOpen()) {
                        e.preventDefault();
                        nav.openModal();
                      }
                    }, true);
                  }

                  if (window.hashParams.has('quick-nav')) {
                    requestAnimationFrame(function () { this.openModal(); }.bind(this));
                  }
                }

                isOpen() {
                  return !!(this.modal && this.modal.open);
                }

                openModal() {
                  this.items = scrapeItems();
                  this.input.value = '';
                  this.selected = 0;
                  this.render();
                  this.modal.showModal();
                  this.input.focus();
                  window.hashParams.set('quick-nav', '');
                }

                closeModal() {
                  if (this.modal.open) this.modal.close();
                }

                onKeydown(e) {
                  if (e.key === 'ArrowDown') {
                    e.preventDefault();
                    this.move(1);
                  } else if (e.key === 'ArrowUp') {
                    e.preventDefault();
                    this.move(-1);
                  } else if (e.key === 'Enter') {
                    e.preventDefault();
                    this.choose(e.shiftKey);
                  }
                }

                move(delta) {
                  if (this.matches.length === 0) return;
                  this.selected = (this.selected + delta + this.matches.length) % this.matches.length;
                  this.highlight();
                }

                choose(keepOpen) {
                  var match = this.matches[this.selected];
                  if (!match) return;
                  window.hashParams.remove('quick-nav');
                  var url = new URL(match.link, window.location.href);
                  url.hash = keepOpen ? 'quick-nav' : '';
                  window.location.href = url.toString();
                }

                highlight() {
                  for (var i = 0; i < this.itemEls.length; i++) {
                    var on = i === this.selected;
                    this.itemEls[i].classList.toggle('selected', on);
                    if (on) this.itemEls[i].scrollIntoView({ block: 'nearest' });
                  }
                }

                render() {
                  var self = this;
                  var ranked = rank(this.input.value.trim(), this.items);
                  this.results.innerHTML = '';
                  this.matches = [];
                  this.itemEls = [];

                  GROUPS.forEach(function (group) {
                    var groupItems = ranked.filter(function (m) { return m.group === group.key; });
                    if (groupItems.length === 0) return;
                    var header = document.createElement('li');
                    header.className = 'group';
                    header.textContent = group.title;
                    self.results.appendChild(header);
                    groupItems.forEach(function (match) {
                      var index = self.matches.length;
                      self.matches.push(match);
                      var li = document.createElement('li');
                      li.textContent = match.text;
                      if (index === self.selected) li.classList.add('selected');
                      li.addEventListener('mousemove', function () {
                        self.selected = index;
                        self.highlight();
                      });
                      li.addEventListener('click', function () {
                        self.selected = index;
                        self.choose();
                      });
                      self.results.appendChild(li);
                      self.itemEls.push(li);
                    });
                  });

                  if (this.matches.length === 0) {
                    var empty = document.createElement('li');
                    empty.className = 'empty';
                    empty.textContent = 'No matches';
                    this.results.appendChild(empty);
                  }
                }
              }

              if (!customElements.get('quick-nav')) customElements.define('quick-nav', QuickNav);
            })();
          |||;

          {
            local c = self,
            fragment:: error 'HtmlPage requires a fragment',
            breadcrumbs:: { html: [] },
            html: [
              { doctype: 'html' },
              {
                element: 'html',
                children: [
                  {
                    element: 'head',
                    children: [
                      { element: 'style', children: [pageStyle] },
                      { element: 'script', children: [{ html: hashScript }] },
                    ],
                  },
                  {
                    element: 'body',
                    children: [
                      { element: 'div', attributes: { class: 'deck' }, children: [c.breadcrumbs, c.fragment] },
                      { element: 'quick-nav' },
                      { element: 'script', children: [{ html: navScript }] },
                    ],
                  },
                ],
              },
            ],
          },
        resource:
          local list =
            local style = |||
              @scope (.list) {
                :scope {
                  font-family: monospace;
                  display: inline-flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
                a {
                  color: var(--primary-color);
                  border-radius: 0.5em;
                }
                a:hover {
                  text-decoration: none;
                }
                a:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                ul {
                  list-style: none;
                  margin: 0;
                  padding: 0;
                }
                :scope.columns {
                  flex-direction: row;
                  flex-wrap: wrap;
                  align-items: flex-start;
                }
                .list-column {
                  display: flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
              }
            |||;

            local itemList = {
              local c = self,
              items:: error 'ItemList requires items',
              html: {
                element: 'ul',
                children: [
                  {
                    element: 'li',
                    children: [{
                      element: 'a',
                      attributes: { href: item.link } + (
                        if std.get(item, 'external', false)
                        then { target: '_blank', rel: 'noopener noreferrer' }
                        else {}
                      ),
                      children: [item.text],
                    }],
                  }
                  for item in c.items
                ],
              },
            };

            local card = {
              local c = self,
              title:: null,
              items:: error 'Card requires items',
              lines:: std.length(c.items) + (if c.title == null then 0 else 1),
              html: {
                element: 'nav',
                attributes: { class: 'card' },
                children:
                  (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                  + [itemList { items:: c.items }],
              },
            };

            local column = {
              local c = self,
              cards:: error 'Column requires cards',
              html: {
                element: 'div',
                attributes: { class: 'list-column' },
                children: [card.html for card in c.cards],
              },
            };

            local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

            local distribute(cards, count) =
              local target = lineCount(cards) / count;
              std.foldl(
                function(columns, card)
                  local last = columns[std.length(columns) - 1];
                  if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                  then columns + [[card]]
                  else columns[:std.length(columns) - 1] + [last + [card]],
                cards,
                [[]]
              );

            {
              local c = self,
              items:: error 'List requires items',
              groups:: [],
              columns:: 1,
              style:: '',
              local cards =
                (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
                + [card { title:: group.title, items:: group.items } for group in c.groups],
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'aside',
                  attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                  children:
                    if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                    else [card.html for card in cards],
                },
              ],
            };
          local yaml =
            local yaml = {
              local c = self,

              indent(depth)::
                std.join('', std.makeArray(depth * 2, function(_) ' ')),

              scalar(v)::
                if std.type(v) == 'null' then 'null'
                else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
                else if std.type(v) == 'object' then '{}'
                else if std.type(v) == 'array' then '[]'
                else '%s' % v,

              at(links, k)::
                if std.isObject(links) && std.isString(k) then std.get(links, k, null)
                else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
                else null,

              href(target)::
                if std.isString(target) then target
                else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
                else null,

              link(target, children, style)::
                local href = c.href(target);
                if href == null then { element: 'span', attributes: { style: style }, children: children }
                else { element: 'a', attributes: { href: href, style: style }, children: children },

              key(k, target)::
                c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

              value(v, target)::
                if c.href(target) == null then c.scalar(v)
                else c.link(target, [c.scalar(v)], 'color: inherit'),

              isMultiline(v)::
                std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

              leaf:: {
                local l = self,
                prefix:: [],
                data:: error 'leaf requires data',
                target:: null,
                depth:: 0,
                html:
                  if !c.isMultiline(l.data) then
                    [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                  else
                    local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                    local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                    local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                    [{ element: 'div', children: l.prefix + [indicator] }] + [
                      { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                      for line in lines
                    ],
              },

              isLeaf(value)::
                !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

              mapLeaves(value, fn, path=[])::
                if c.isLeaf(value) then fn(path, value)
                else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
                else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

              row(key, value, links, depth, bullet)::
                if !c.isLeaf(value) then
                  [{ element: 'div', children: [
                    c.indent(depth),
                    bullet,
                    c.key(key, null),
                    ':',
                  ] }] + c.children(value, links, depth + 1)
                else
                  (c.leaf {
                     prefix:: [
                       c.indent(depth),
                       bullet,
                       c.key(key, c.at(links, 'key')),
                       ': ',
                     ],
                     data:: value,
                     target:: c.at(links, 'value'),
                     depth:: depth,
                   }).html,

              children(value, links, depth)::
                if std.type(value) == 'object' then
                  std.flatMap(
                    function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                    std.objectKeysValues(value)
                  )
                else
                  std.flatMap(
                    function(i)
                      local item = value[i];
                      local itemLinks = c.at(links, i);
                      if std.type(item) == 'object' then
                        local kvs = std.objectKeysValues(item);
                        c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                        std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                      else
                        (c.leaf {
                           prefix:: [c.indent(depth), '- '],
                           data:: item,
                           target:: c.at(itemLinks, 'value'),
                           depth:: depth,
                         }).html,
                    std.range(0, std.length(value) - 1)
                  ),
            };

            local style = |||
              .yaml {
                white-space: pre-wrap;
                word-break: break-all;
              }
              .yaml a {
                text-decoration: none;
              }
              .yaml a:hover {
                text-decoration: underline;
              }
            |||;

            {
              local c = self,
              data:: error 'Yaml requires data',
              embeddedLinks:: null,
              mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
              html: [
                { element: 'style', children: [style] },
                { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
              ],
            };

          local style = |||
            .resource {
              display: flex;
              flex-wrap: wrap;
              align-items: flex-start;
              gap: 0.25em;
            }
            .resource > .yaml,
            .resource > .tree {
              flex: 1 1 0;
              min-width: 0;
            }
            .resource.stacked {
              flex-direction: column;
              flex-wrap: nowrap;
            }
            .resource.stacked > .yaml,
            .resource.stacked > .tree {
              flex: none;
            }
          |||;

          {
            local c = self,
            data:: error 'Resource requires data',
            content:: yaml { data:: c.data },
            items:: [],
            groups:: [],
            columns:: 1,
            stacked:: false,
            local links =
              if std.length(c.items) > 0 || std.length(c.groups) > 0 then
                [list { items:: c.items, groups:: c.groups, columns:: c.columns, style:: ' min-width: 8em;' }]
              else [],
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: if c.stacked then 'resource stacked' else 'resource' },
                children: if c.stacked then [c.content] + links else links + [c.content],
              },
            ],
          },
        failure:
          local style = |||
            @scope (.failure-card) {
              :scope.card {
                display: inline-flex;
                flex-direction: column;
                gap: 0.5em;
                padding: 0.75em 1em;
                border-color: var(--error-color);
                font-family: monospace;
              }
              .failure-title {
                margin: 0;
                color: var(--error-color);
                font-weight: bold;
              }
              .failure-message {
                margin: 0;
                white-space: pre-wrap;
                overflow-wrap: anywhere;
              }
            }
          |||;

          {
            local c = self,
            failure:: error 'Failure requires failure',
            local code = std.get(c.failure, 'code', null),
            local reason = std.get(c.failure, 'reason', null),
            local message = std.get(c.failure, 'message', null),
            local title = std.join(' ', [std.toString(part) for part in [code, reason] if part != null && part != '']),
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: 'card failure-card', role: 'alert' },
                children: [
                  { element: 'p', attributes: { class: 'failure-title' }, children: [if title == '' then 'Failure' else title] },
                ] + (
                  if message == null || message == '' then []
                  else [{ element: 'p', attributes: { class: 'failure-message' }, children: [std.toString(message)] }]
                ),
              },
            ],
          },
        breadcrumbs:
          local isVar(seg) = std.length(seg) > 0 && seg[0] == '$';
          local varName(seg) = std.substr(seg, 1, std.length(seg) - 1);
          local varValue(node, name) =
            if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else std.get(node, name, '');

          local style = |||
            @scope (.breadcrumbs) {
              :scope {
                font-family: monospace;
                display: flex;
                flex-wrap: wrap;
                align-items: center;
                gap: 0.4em;
                width: fit-content;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.5em 0.75em;
              }
              a {
                color: var(--primary-color);
                text-decoration: none;
                border-radius: 0.5em;
              }
              a:hover {
                text-decoration: underline;
              }
              a:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .key {
                opacity: 0.55;
              }
              .sep {
                opacity: 0.4;
              }
              .current {
                color: var(--on-background-color);
              }
            }
          |||;

          local crumbInner = {
            local c = self,
            name:: null,
            value:: error 'crumbInner requires value',
            html:
              if c.name == null then [c.value]
              else [{ element: 'span', attributes: { class: 'key' }, children: [c.name + '/'] }, c.value],
          };

          {
            local c = self,
            pathTemplate:: [],
            node:: {},
            local crumbs =
              std.foldl(
                function(acc, seg)
                  local entry =
                    if isVar(seg) then
                      local v = varName(seg);
                      local val = std.toString(varValue(c.node, v));
                      { url: acc.url + '/' + v + '/' + val, name: v, value: val }
                    else
                      { url: acc.url + '/' + seg, name: null, value: seg };
                  {
                    url: entry.url,
                    crumbs: acc.crumbs + [{ name: entry.name, value: entry.value, queryPath: entry.url }],
                  },
                c.pathTemplate,
                { url: '/root', crumbs: [{ name: null, value: 'root', queryPath: '/root' }] }
              ).crumbs,
            html:
              if std.length(c.pathTemplate) == 0 then []
              else [
                { element: 'style', children: [style] },
                {
                  element: 'nav',
                  attributes: { class: 'breadcrumbs' },
                  children: std.flattenArrays([
                    (if i > 0 then [{ element: 'span', attributes: { class: 'sep' }, children: ['›'] }] else []) +
                    [
                      if i == std.length(crumbs) - 1
                      then { element: 'span', attributes: { class: 'current' }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] }
                      else { element: 'a', attributes: { href: crumbs[i].queryPath }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] },
                    ]
                    for i in std.range(0, std.length(crumbs) - 1)
                  ]),
                },
              ],
          },
        action:
          local controlsLib =
            local text(value) = if value == null then null else std.toString(value);

            local option = {
              local c = self,
              value:: error 'option requires a value',
              selected:: false,
              html: {
                element: 'option',
                attributes: { value: c.value, selected: c.selected },
                children: [c.value],
              },
            };

            local numberControl = {
              local c = self,
              name:: error 'numberControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
              },
            };

            local textControl = {
              local c = self,
              name:: error 'textControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'text', name: c.name, value: c.value },
              },
            };

            local selectControl = {
              local c = self,
              name:: error 'selectControl requires a name',
              options:: error 'selectControl requires options',
              value:: null,
              local current = if c.value == null then '' else std.toString(c.value),
              html: {
                element: 'select',
                attributes: { name: c.name },
                children: [
                  option { value:: v, selected:: v == current }
                  for v in [''] + c.options
                ],
              },
            };

            local multiSelectControl = {
              local c = self,
              name:: error 'multiSelectControl requires a name',
              options:: error 'multiSelectControl requires options',
              value:: null,
              local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
              html: {
                element: 'select',
                attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                children: [
                  option { value:: v, selected:: std.member(current, v) }
                  for v in c.options
                ],
              },
            };

            local repeatedTextControl = {
              local c = self,
              name:: error 'repeatedTextControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
              ],
            };

            local hiddenControl = {
              local c = self,
              name:: error 'hiddenControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
              ],
            };

            local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

            local itemSpec(spec) =
              local items = std.get(spec, 'items', 'string');
              if std.isObject(items) then items else { type: items };

            local scalarTypes = ['number', 'string', 'boolean'];

            local scalarControl = {
              local c = self,
              spec:: error 'scalarControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(c.spec),
              html:
                if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                else (textControl { name:: c.name, value:: c.value }).html,
            };

            local arrayControl = {
              local c = self,
              spec:: error 'arrayControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(itemSpec(c.spec)),
              html:
                if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                else (repeatedTextControl { name:: c.name, value:: c.value }).html,
            };

            {
              scalarTypes: scalarTypes,
              scalarControl: scalarControl,
              arrayControl: arrayControl,
              hiddenControl: hiddenControl,
            };
          local script = |||
            function isDirty(controls) {
              return Array.prototype.some.call(controls, function (control) {
                if (control.options) {
                  const defaultIndex = Array.prototype.findIndex.call(control.options, function (option) {
                    return option.defaultSelected;
                  });
                  return control.selectedIndex !== Math.max(defaultIndex, 0);
                }
                return control.value !== control.defaultValue;
              });
            }

            if (typeof HTMLElement !== 'undefined') {
              class ActionCard extends HTMLElement {
                connectedCallback() {
                  this.update = this.update.bind(this);
                  this.addEventListener('input', this.update);
                  this.addEventListener('change', this.update);
                  window.addEventListener('pageshow', this.update);
                  this.update();
                }

                disconnectedCallback() {
                  window.removeEventListener('pageshow', this.update);
                }

                update() {
                  const apply = this.querySelector('form.apply button');
                  if (!apply) return;
                  apply.disabled = isDirty(this.querySelectorAll('form.params input, form.params select'));
                }
              }

              if (!customElements.get('action-card')) customElements.define('action-card', ActionCard);
            }

            if (typeof module !== 'undefined' && module.exports) {
              module.exports = { isDirty };
            }
          |||;

          local style = |||
            @scope (.action) {
              :scope {
                font-family: monospace;
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.75em;
                padding: 0.5em;
              }
              p {
                margin: 0;
              }
              form {
                margin: 0;
              }
              form.params {
                display: flex;
                flex-direction: column;
                gap: 0.5em;
              }
              label {
                display: flex;
                align-items: baseline;
                gap: 0.75em;
              }
              input, select {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 0.6em;
              }
              input:focus, select:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .issue {
                color: var(--error-color);
              }
              .issue.hint {
                color: inherit;
                opacity: 0.6;
              }
              .planned {
                opacity: 0.6;
              }
              .buttons {
                display: flex;
                gap: 0.5em;
                align-self: flex-end;
              }
              button {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.4em 1em;
                cursor: pointer;
              }
              button:hover {
                color: var(--primary-color);
                border-color: var(--primary-color);
              }
              button:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              button:disabled {
                opacity: 0.4;
                cursor: not-allowed;
              }
              button:disabled:hover {
                color: var(--on-background-color);
                border-color: var(--border-color);
              }
            }
          |||;

          local paramsFormId = 'action-params';

          local planned = {
            local c = self,
            at:: error 'planned requires at',
            html: {
              element: 'p',
              attributes: { class: 'planned' },
              children: [
                'Planned ',
                { element: 'time', attributes: { datetime: c.at }, children: [std.strReplace(std.substr(c.at, 0, 19), 'T', ' ')] },
              ],
            },
          };

          local issue = {
            local c = self,
            message:: error 'issue requires a message',
            hint:: false,
            html: {
              element: 'p',
              attributes: { class: if c.hint then 'issue hint' else 'issue' },
              children: [c.message],
            },
          };

          local field = {
            local c = self,
            spec:: error 'field requires a spec',
            params:: {},
            initialValues:: {},
            issues:: [],
            local name = c.spec.name,
            local present = std.objectHas(c.params, name),
            local initial = std.objectHas(c.initialValues, name),
            local value = if present then c.params[name] else if initial then c.initialValues[name] else null,
            html:
              if std.member(controlsLib.scalarTypes, c.spec.type) then [{
                element: 'label',
                children: [
                  { element: 'span', children: [name] },
                  controlsLib.scalarControl { spec:: c.spec, value:: value },
                ],
              }] + [
                issue { message:: i.message, hint:: !present }
                for i in c.issues
                if present || !initial
              ]
              else controlsLib.hiddenControl { name:: name, value:: value },
          };

          local paramsForm = {
            local c = self,
            paramSpecs:: [],
            params:: {},
            initialValues:: {},
            issues:: [],
            html: {
              element: 'form',
              attributes: { id: paramsFormId, class: 'params', method: 'get', autocomplete: 'off' },
              children: [
                field {
                  spec:: spec,
                  params:: c.params,
                  initialValues:: c.initialValues,
                  issues:: [i for i in c.issues if std.get(i, 'param', null) == spec.name],
                }
                for spec in c.paramSpecs
              ],
            },
          };

          local planButton = {
            html: {
              element: 'button',
              attributes: { type: 'submit', form: paramsFormId },
              children: ['Plan'],
            },
          };

          local applyForm = {
            local c = self,
            evaluationId:: error 'applyForm requires an evaluationId',
            label:: 'Apply',
            html: {
              element: 'form',
              attributes: { class: 'apply', method: 'post', action: '/exec' },
              children: [
                { element: 'input', attributes: { type: 'hidden', name: 'evaluationId', value: c.evaluationId } },
                { element: 'button', attributes: { type: 'submit' }, children: [c.label] },
              ],
            },
          };

          {
            local c = self,
            evaluationId:: error 'Action requires an evaluationId',
            evaluatedAt:: '',
            summary:: '',
            label:: 'Apply',
            paramSpecs:: [],
            params:: {},
            initialValues:: {},
            action:: null,
            local hasParams = std.length(c.paramSpecs) > 0,
            local issues = if c.action != null && std.objectHas(c.action, 'issues') then c.action.issues else [],
            local applicable = c.action != null && !std.objectHas(c.action, 'issues'),
            local paramNames = [spec.name for spec in c.paramSpecs if std.member(controlsLib.scalarTypes, spec.type)],
            local formIssues = [i for i in issues if !std.member(paramNames, std.get(i, 'param', null))],
            html: [
              { element: 'style', children: [style] },
            ] + (if hasParams then [{ element: 'script', children: [{ html: script }] }] else []) + [
              {
                element: 'action-card',
                attributes: { class: 'action card' },
                children:
                  (if c.summary != '' then [{ element: 'p', children: [c.summary] }] else []) +
                  (if c.evaluatedAt != '' then [planned { at:: c.evaluatedAt }] else []) +
                  [
                    issue { message:: if std.objectHas(i, 'param') then '%s: %s' % [i.param, i.message] else i.message }
                    for i in formIssues
                  ] +
                  (if hasParams then [paramsForm { paramSpecs:: c.paramSpecs, params:: c.params, initialValues:: c.initialValues, issues:: issues }] else []) +
                  [{
                    element: 'div',
                    attributes: { class: 'buttons' },
                    children:
                      (if hasParams then [planButton] else []) +
                      (if applicable then [applyForm { evaluationId:: c.evaluationId, label:: c.label }] else []),
                  }],
              },
            ],
          },
        params:
          local controlsLib =
            local text(value) = if value == null then null else std.toString(value);

            local option = {
              local c = self,
              value:: error 'option requires a value',
              selected:: false,
              html: {
                element: 'option',
                attributes: { value: c.value, selected: c.selected },
                children: [c.value],
              },
            };

            local numberControl = {
              local c = self,
              name:: error 'numberControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
              },
            };

            local textControl = {
              local c = self,
              name:: error 'textControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'text', name: c.name, value: c.value },
              },
            };

            local selectControl = {
              local c = self,
              name:: error 'selectControl requires a name',
              options:: error 'selectControl requires options',
              value:: null,
              local current = if c.value == null then '' else std.toString(c.value),
              html: {
                element: 'select',
                attributes: { name: c.name },
                children: [
                  option { value:: v, selected:: v == current }
                  for v in [''] + c.options
                ],
              },
            };

            local multiSelectControl = {
              local c = self,
              name:: error 'multiSelectControl requires a name',
              options:: error 'multiSelectControl requires options',
              value:: null,
              local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
              html: {
                element: 'select',
                attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                children: [
                  option { value:: v, selected:: std.member(current, v) }
                  for v in c.options
                ],
              },
            };

            local repeatedTextControl = {
              local c = self,
              name:: error 'repeatedTextControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
              ],
            };

            local hiddenControl = {
              local c = self,
              name:: error 'hiddenControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
              ],
            };

            local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

            local itemSpec(spec) =
              local items = std.get(spec, 'items', 'string');
              if std.isObject(items) then items else { type: items };

            local scalarTypes = ['number', 'string', 'boolean'];

            local scalarControl = {
              local c = self,
              spec:: error 'scalarControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(c.spec),
              html:
                if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                else (textControl { name:: c.name, value:: c.value }).html,
            };

            local arrayControl = {
              local c = self,
              spec:: error 'arrayControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(itemSpec(c.spec)),
              html:
                if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                else (repeatedTextControl { name:: c.name, value:: c.value }).html,
            };

            {
              scalarTypes: scalarTypes,
              scalarControl: scalarControl,
              arrayControl: arrayControl,
              hiddenControl: hiddenControl,
            };

          local style = |||
            @scope (.table-params) {
              :scope.card {
                padding: 0.25em;
              }
              :scope {
                font-family: monospace;
              }
              summary {
                cursor: pointer;
                color: var(--primary-color);
                padding: 0.3em 0.4em;
                user-select: none;
              }
              form {
                display: flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.75em;
                margin: 0;
                padding: 0.3em 0.4em 0.6em;
              }
              .group {
                display: flex;
                flex-direction: column;
                gap: 0.3em;
              }
              .group-title {
                opacity: 0.6;
              }
              .fields {
                display: flex;
                flex-wrap: wrap;
                align-items: flex-end;
                gap: 0.5em 1em;
              }
              label {
                display: flex;
                flex-direction: column;
                gap: 0.2em;
              }
              .values {
                display: flex;
                flex-direction: column;
                gap: 0.2em;
              }
              input, select {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 0.6em;
              }
              input:focus, select:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .buttons {
                display: flex;
                align-items: center;
                gap: 0.75em;
              }
              button {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 1em;
                cursor: pointer;
              }
              button:hover, button:focus {
                color: var(--primary-color);
                border-color: var(--primary-color);
              }
              a {
                color: var(--primary-color);
              }
            }
          |||;

          local isSet(value) = value != null && value != '' && value != [];

          local roleOf(spec) = std.get(spec, 'role', null);

          local field = {
            local c = self,
            spec:: error 'field requires a spec',
            value:: null,
            html: {
              element: 'label',
              children: [
                { element: 'span', children: [c.spec.name] },
                if c.spec.type == 'array' then {
                  element: 'div',
                  attributes: { class: 'values' },
                  children: [controlsLib.arrayControl { spec:: c.spec, value:: c.value }],
                }
                else controlsLib.scalarControl { spec:: c.spec, value:: c.value },
              ],
            },
          };

          local group = {
            local c = self,
            title:: error 'group requires a title',
            specs:: error 'group requires specs',
            params:: {},
            html: {
              element: 'div',
              attributes: { class: 'group' },
              children: [
                { element: 'span', attributes: { class: 'group-title' }, children: [c.title] },
                {
                  element: 'div',
                  attributes: { class: 'fields' },
                  children: [field { spec:: spec, value:: std.get(c.params, spec.name, null) } for spec in c.specs],
                },
              ],
            },
          };

          local clearLink = {
            local c = self,
            href:: error 'clearLink requires an href',
            html: { element: 'a', attributes: { href: c.href }, children: ['Clear'] },
          };

          {
            local c = self,
            paramSpecs:: [],
            params:: {},
            clearHref:: null,
            open:: true,
            local filterSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'filter'],
            local sortSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'sort'],
            local keptSpecs = [spec for spec in c.paramSpecs if !std.member(['filter', 'sort', 'pagination'], roleOf(spec))],
            local active = std.length([spec for spec in filterSpecs + sortSpecs if isSet(std.get(c.params, spec.name, null))]),
            local hasFilters = std.length(filterSpecs) > 0,
            local hasSort = std.length(sortSpecs) > 0,
            local title = if hasFilters && hasSort then 'Filter & sort' else if hasFilters then 'Filter' else 'Sort',
            visible:: hasFilters || hasSort,
            html: [
              { element: 'style', children: [style] },
              {
                element: 'details',
                attributes: { class: 'card table-params', open: c.open || active > 0 },
                children: [
                  { element: 'summary', children: [title + (if active > 0 then ' (%d)' % active else '')] },
                  {
                    element: 'form',
                    attributes: { method: 'get' },
                    children:
                      (if hasFilters then [group { title:: 'Filter', specs:: filterSpecs, params:: c.params }] else []) +
                      (if hasSort then [group { title:: 'Sort', specs:: sortSpecs, params:: c.params }] else []) +
                      [controlsLib.hiddenControl { name:: spec.name, value:: std.get(c.params, spec.name, null) } for spec in keptSpecs] +
                      [{
                        element: 'div',
                        attributes: { class: 'buttons' },
                        children:
                          [{ element: 'button', attributes: { type: 'submit' }, children: ['Apply'] }] +
                          (if active > 0 && c.clearHref != null then [clearLink { href:: c.clearHref }] else []),
                      }],
                  },
                ],
              },
            ],
          },
      };
      local html = {
        manifestHtml(tree): std.native('invoke:html')('manifestHtml', [tree]),
      };

      local isNode(value) =
        std.type(value) == 'object' && std.objectHas(value, '_node') && std.objectHasAll(value, '_queryPath');

      local collectNeighbors(obj, textPrefix='', exclude=[], linkStrings=false, parent=[]) =
        std.flatMap(
          function(k)
            if std.member(exclude, k) || std.substr(k, 0, 1) == '_' then []
            else
              local value = obj[k];
              local textPath = if textPrefix == '' then k else '%s/%s' % [textPrefix, k];
              if isNode(value) then [{ link: value._queryPath, text: textPath, name:: k, parent:: parent }]
              else if std.type(value) == 'object' then collectNeighbors(value, textPath, exclude, linkStrings, parent + [k])
              else if linkStrings && std.type(value) == 'string' then [{ link: value, text: textPath, external: true, name:: k, parent:: parent }]
              else [],
          std.objectFields(obj)
        );

      local linksItems(obj) =
        local links = std.get(obj, 'links', {});
        if std.type(links) != 'object' then []
        else std.flatMap(
          function(k)
            local value = links[k];
            if isNode(value) then [{ link: value._queryPath, text: k }]
            else if std.type(value) == 'string' then [{ link: value, text: k, external: true }]
            else [],
          std.objectFields(links)
        );

      local filterItems(obj, title, items) =
        local hidden = std.get(std.get(std.get(obj, 'list', {}), 'hiddenItems', {}), title, []);
        [item for item in items if !std.member(hidden, item.text)];

      local groupByParent(prefix, items) =
        if std.all([std.length(item.parent) == 0 for item in items]) then [{ title: prefix, items: items }]
        else
          local titleOf(item) = std.join('/', [prefix] + item.parent);
          [
            { title: title, items: [item { text: item.name } for item in items if titleOf(item) == title] }
            for title in std.set([titleOf(item) for item in items])
          ];

      local linksGroups(obj) =
        local links = std.get(obj, 'links', {});
        if std.type(links) != 'object' then []
        else std.flatMap(
          function(k)
            local value = links[k];
            if std.type(value) == 'object' && !isNode(value) then [
              group
              for parent in groupByParent(k, collectNeighbors(value, linkStrings=true))
              for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
            ]
            else [],
          std.objectFields(links)
        );

      local curatedLinks(obj) =
        std.set([
          item.link
          for item in linksItems(obj) + std.flatMap(function(group) group.items, linksGroups(obj))
        ]);

      local neighborKeys(obj) = [
        k
        for k in std.objectFields(obj)
        if !std.member(['data', '_view', 'links'], k) && std.substr(k, 0, 1) != '_' && std.type(obj[k]) == 'object'
      ];

      local nodeGroupsSpec(obj) = std.get(std.get(obj, 'list', {}), 'nodeGroups', {});

      local nodeGroupedKeys(obj) =
        local spec = nodeGroupsSpec(obj);
        std.set(std.flattenArrays([spec[title] for title in std.objectFields(spec)]));

      local neighborItems(obj) =
        local curated = curatedLinks(obj);
        local grouped = nodeGroupedKeys(obj);
        filterItems(obj, '', [
          { link: obj[k]._queryPath, text: k }
          for k in neighborKeys(obj)
          if isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated) && !std.setMember(k, grouped)
        ] + linksItems(obj));

      local nodeGroups(obj) =
        local spec = nodeGroupsSpec(obj);
        local curated = curatedLinks(obj);
        [
          group
          for title in std.objectFields(spec)
          for group in [{
            title: title,
            items: filterItems(obj, title, [
              { link: obj[k]._queryPath, text: k }
              for k in spec[title]
              if std.objectHas(obj, k) && isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated)
            ]),
          }]
          if std.length(group.items) > 0
        ];

      local childGroups(obj) =
        local curated = curatedLinks(obj);
        [
          group
          for k in neighborKeys(obj)
          if !isNode(obj[k])
          for parent in groupByParent(k, [item for item in collectNeighbors(obj[k]) if !std.setMember(item.link, curated)])
          for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
          if std.length(group.items) > 0
        ];

      local orderGroups(groups, order) =
        local rank = { [order[i]]: i for i in std.range(0, std.length(order) - 1) };
        local keyed = [
          { group: groups[i], key: std.get(rank, groups[i].title, std.length(order) + i) }
          for i in std.range(0, std.length(groups) - 1)
        ];
        [entry.group for entry in std.sort(keyed, function(entry) entry.key)];

      local neighborGroups(obj) =
        local list = std.get(obj, 'list', {});
        local hidden = std.get(list, 'hiddenGroups', []);
        [
          group
          for group in orderGroups(linksGroups(obj) + childGroups(obj) + nodeGroups(obj), std.get(list, 'groupOrder', []))
          if !std.member(hidden, group.title)
        ];

      local safeGet(obj, path) =
        std.foldl(
          function(acc, k)
            if acc != null && std.isObject(acc) && std.objectHasAll(acc, k) then acc[k] else null,
          path,
          obj
        );

      local baseView = {
        local n = self,
        _view:: {
          fragment: error 'view requires a fragment',
          page: c.page {
            fragment:: n._view.fragment,
            breadcrumbs:: c.breadcrumbs { pathTemplate:: std.get($, '_pathTemplate', []), node:: $ },
          },
          html: html.manifestHtml(self.page),
        },
      };

      local listView = baseView {
        _view+:: {
          fragment: c.list {
            items:: neighborItems($),
            groups:: neighborGroups($),
            columns:: std.get(std.get($, 'list', {}), 'columns', 1),
          },
        },
      };

      local yamlView = baseView {
        _view+:: {
          fragment: c.yaml { data:: $.data },
        },
      };

      local columnValue(item, col) =
        if std.objectHasAll(col, 'value') then col.value(item) else safeGet(item, col.path);

      local isAlphanumeric(ch) =
        (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9');

      local labelWords(label) = [
        word
        for word in std.split(std.join('', [if isAlphanumeric(ch) then ch else ' ' for ch in std.stringChars(label)]), ' ')
        if word != ''
      ];

      local lowerCamelCase(label) =
        local parts = labelWords(std.toString(label));
        if std.length(parts) == 0 then ''
        else std.asciiLower(parts[0]) + std.join('', [std.asciiUpper(part[0]) + part[1:] for part in parts[1:]]);

      local columnKey(col) = std.get(col, 'key', lowerCamelCase(col.label));

      local projectItem(item, columns) = {
        [col.key]: value
        for col in columns
        for value in [columnValue(item, col)]
        if value != null
      };

      local tableView = baseView {
        data:: error 'table requires data',
        local table = std.get($, 'table', {}),
        local at = std.get(table, 'at', ['items']),
        local columns = [col { key: columnKey(col) } for col in std.get(table, 'columns', [])],
        local found = safeGet($.data, at),
        local dataItems = if std.isArray(found) then found else [],
        items: [projectItem(item, columns) for item in dataItems],
        local specs = std.get($, '_paramSpecs', []),
        local params = std.get($, '_params', {}),
        local droppedNames = [spec.name for spec in specs if std.member(['filter', 'sort', 'pagination'], std.get(spec, 'role', null))],
        local cleared = $ { _params: { [k]: params[k] for k in std.objectFields(params) if !std.member(droppedNames, k) } },
        _view+:: {
          fragment:
            c.table {
              items:: $.items,
              columns:: columns,
              rowLinks:: linkspecs.rowLinksFor($, std.get($, 'linkSpecs', []), at),
              pagination:: std.get(std.get($, 'links', {}), 'pagination', null),
              params:: c.params {
                paramSpecs:: specs,
                params:: params,
                open:: std.get(std.get(table, 'params', {}), 'open', true),
                clearHref:: if std.objectHasAll(cleared, '_queryPath') then cleared._queryPath else null,
              },
            },
        },
      };

      local treeView = baseView {
        _view+:: {
          fragment:
            local tree = std.get($, 'tree', {});
            c.resource {
              items:: neighborItems($),
              groups:: neighborGroups($),
              columns:: std.get(std.get($, 'list', {}), 'columns', 1),
              content:: c.tree {
                nodes:: std.get(tree, 'nodes', []),
                item:: std.get(tree, 'item', super.item),
              },
            },
        },
      };

      local resourceView = baseView {
        _view+:: {
          fragment: c.resource {
            data:: $.data,
            items:: neighborItems($),
            groups:: neighborGroups($),
            columns:: std.get(std.get($, 'list', {}), 'columns', 1),
            stacked:: std.get(std.get($, 'resource', {}), 'stacked', false),
          },
        },
      };

      local actionView = baseView {
        _view+:: {
          fragment: c.action {
            evaluationId:: std.get($, '_evaluationId', ''),
            evaluatedAt:: std.get($, '_evaluatedAt', ''),
            summary:: std.get($, '_summary', ''),
            paramSpecs:: std.get($, '_paramSpecs', []),
            params:: std.get($, '_params', {}),
            initialValues:: std.get($, '_paramInitialValues', {}),
            action:: std.get($, '_action', null),
          },
        },
      };

      local failureView = failure.withFailure {
        _view+:: {
          fragment: if $._failure != null then c.failure { failure:: $._failure } else super.fragment,
        },
      };

      local withNode = {
        view+: failureView,
        node: self.view + linkspecs.withLinkSpecs,
      };

      {
        default: { view: listView } + withNode,
        list: { view: listView, component: c.list } + withNode,
        table: { view: tableView, component: c.table } + withNode,
        tree: { view: treeView, component: c.tree } + withNode,
        yaml: { view: yamlView, component: c.yaml } + withNode,
        resource: { view: resourceView, component: c.resource } + withNode,
        action: { view: actionView, component: c.action } + withNode,
        failure: { view: failureView, component: c.failure },
        page: { component: c.page },
        breadcrumbs: { component: c.breadcrumbs },
      };

    function(browse)
      a.list.view {
        local n = self,
        datasource:: 'default',
        expr:: error 'List requires expr',
        label:: error 'List requires label',
        link:: error 'List requires link',
        group:: browse.defaultGroup(n),
        response:: browse.result(n.datasource, n.expr, std.get(n, 'from', 'now-5m'), std.get(n, 'to', 'now')),
        data: browse.labelValues(n.response, n.label),
        links: { [n.group]: { [name]: n.link(name) for name in n.data } },
      };
  local nodesLabelsLib =
    local a =
      local failure =
        local isFailure(value) = std.isObject(value) && std.objectHas(value, '_failure');

        {
          isFailure: isFailure,
          withFailure: {
            _failure:: if isFailure(std.get(self, 'response')) then self.response._failure else null,
          },
        };
      local linkspecs =
        local url(u) = std.native('invoke:url')('format', [u]);

        local walk(current, remaining) =
          if std.length(remaining) == 0 then
            if std.type(current) == 'array' then current else [current]
          else
            local next =
              if std.type(current) == 'object' then std.get(current, remaining[0], null)
              else null;
            if next == null then []
            else if std.type(next) == 'array' then
              std.flatMap(function(item) walk(item, remaining[1:]), next)
            else
              walk(next, remaining[1:]);

        local itemPath(item, path) =
          std.foldl(
            function(acc, seg) if std.type(acc) == 'object' then std.get(acc, seg, null) else null,
            path,
            item
          );

        local keyLabels(keySegs, item) = [
          if std.objectHas(seg, 'const') then seg.const else std.toString(itemPath(item, seg.path))
          for seg in keySegs
        ];

        local nestEntries(entries, depth) =
          local nestGroup(group) =
            local ending = [e for e in group if std.length(e.labels) == depth + 1];
            local deeper = [e for e in group if std.length(e.labels) > depth + 1];
            if std.length(deeper) == 0 then ending[std.length(ending) - 1].value
            else if std.length(ending) == 0 then nestEntries(deeper, depth + 1)
            else ending[std.length(ending) - 1].value + nestEntries(deeper, depth + 1);
          local sorted = std.sort(entries, function(e) e.labels[depth]);
          local n = std.length(sorted);
          local starts = [i for i in std.range(0, n - 1) if i == 0 || sorted[i].labels[depth] != sorted[i - 1].labels[depth]];
          local bounds = starts + [n];
          {
            [sorted[bounds[j]].labels[depth]]: nestGroup(sorted[bounds[j]:bounds[j + 1]])
            for j in std.range(0, std.length(starts) - 1)
          };

        local splitPrefix(valueSegs) =
          if std.length(valueSegs) == 0 then { prefix: [], suffix: [] }
          else if std.objectHas(valueSegs[0], 'param') || std.objectHas(valueSegs[0], 'path') then { prefix: [], suffix: valueSegs }
          else
            local rest = splitPrefix(valueSegs[1:]);
            { prefix: [valueSegs[0]] + rest.prefix, suffix: rest.suffix };

        local originValue(node, name) =
          if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else node[name];

        local resolveBase(root, node, prefixSegs) =
          std.foldl(
            function(acc, seg)
              if std.objectHas(seg, 'const') then acc[seg.const]
              else acc[seg.origin](std.toString(originValue(node, seg.origin))),
            prefixSegs,
            root
          );

        local resolveKey(spec, item) =
          if std.type(spec) == 'string' then spec
          else
            local raw = itemPath(item, spec.path);
            if std.objectHas(spec, 'transform') then spec.transform(raw) else raw;

        local resolveFromBase(base, item, suffixSegs) =
          std.foldl(
            function(acc, seg)
              if std.objectHas(seg, 'param') then
                acc[resolveKey(seg.param, item)](std.toString(itemPath(item, seg.path)))
              else if std.objectHas(seg, 'const') then
                acc[seg.const]
              else
                acc[resolveKey(seg, item)],
            suffixSegs,
            base
          );

        local resolvable(item, valueSegs) =
          std.all(
            [itemPath(item, seg.path) != null for seg in valueSegs if std.objectHas(seg, 'path')] +
            [
              itemPath(item, seg.param.path) != null
              for seg in valueSegs
              if std.objectHas(seg, 'param') && std.type(seg.param) == 'object'
            ]
          );

        local resolveLiteralSegment(node, item, seg) =
          if std.objectHas(seg, 'const') then seg.const
          else if std.objectHas(seg, 'origin') then std.toString(originValue(node, seg.origin))
          else resolveKey(seg, item);

        local resolveLiteralSegments(node, item, segs) =
          std.foldl(function(acc, seg) acc + resolveLiteralSegment(node, item, seg), segs, '');

        local resolveUrl(node, item, literal) =
          local query = std.get(literal, 'query', {});
          url({
            scheme: std.get(literal, 'scheme', null),
            host: resolveLiteralSegments(node, item, std.get(literal, 'host', [])),
            path: [resolveLiteralSegment(node, item, seg) for seg in std.get(literal, 'path', [])],
            params: { [k]: resolveLiteralSegments(node, item, query[k]) for k in std.objectFields(query) },
          });

        local urlSegments(literal) =
          std.get(literal, 'host', []) + std.get(literal, 'path', [])
          + std.flattenArrays([literal.query[k] for k in std.objectFields(std.get(literal, 'query', {}))]);

        local specEntries(node, spec, root) =
          if std.type(spec.value) == 'object' then
            local segs = urlSegments(spec.value);
            [
              if resolvable(item, segs)
              then { labels: keyLabels(spec.keys, item), value: resolveUrl(node, item, spec.value) }
              else null
              for item in walk(node.data, spec.at)
            ]
          else
            local split = splitPrefix(spec.value);
            local base = resolveBase(root, node, split.prefix);
            [
              if resolvable(item, spec.value)
              then { labels: keyLabels(spec.keys, item), value: resolveFromBase(base, item, split.suffix) }
              else null
              for item in walk(node.data, spec.at)
            ];

        local linksFromEntries(entriesPerSpec) =
          local entries = [e for entries in entriesPerSpec for e in entries if e != null];
          if std.length(entries) == 0 then {} else nestEntries(entries, 0);

        local buildLinks(node, specs, root=import 'root') =
          linksFromEntries([specEntries(node, spec, root) for spec in specs]);

        local rowLinksFor(node, specs, at) =
          local matches = [i for i in std.range(0, std.length(specs) - 1) if specs[i].at == at];
          if std.length(matches) == 0 then []
          else
            local entries =
              if std.objectHasAll(node, '_linkEntries') then node._linkEntries[matches[0]]
              else specEntries(node, specs[matches[0]], import 'root');
            [if e == null then null else e.value for e in entries];

        {
          buildLinks: buildLinks,
          rowLinksFor: rowLinksFor,
          withLinkSpecs: {
            linkSpecs:: [],
            _linkEntries:: [specEntries(self, spec, import 'root') for spec in self.linkSpecs],
            links: linksFromEntries(self._linkEntries),
          },
        };
      local c = {
        list:
          local style = |||
            @scope (.list) {
              :scope {
                font-family: monospace;
                display: inline-flex;
                flex-direction: column;
                gap: 0.25em;
              }
              a {
                color: var(--primary-color);
                border-radius: 0.5em;
              }
              a:hover {
                text-decoration: none;
              }
              a:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              ul {
                list-style: none;
                margin: 0;
                padding: 0;
              }
              :scope.columns {
                flex-direction: row;
                flex-wrap: wrap;
                align-items: flex-start;
              }
              .list-column {
                display: flex;
                flex-direction: column;
                gap: 0.25em;
              }
            }
          |||;

          local itemList = {
            local c = self,
            items:: error 'ItemList requires items',
            html: {
              element: 'ul',
              children: [
                {
                  element: 'li',
                  children: [{
                    element: 'a',
                    attributes: { href: item.link } + (
                      if std.get(item, 'external', false)
                      then { target: '_blank', rel: 'noopener noreferrer' }
                      else {}
                    ),
                    children: [item.text],
                  }],
                }
                for item in c.items
              ],
            },
          };

          local card = {
            local c = self,
            title:: null,
            items:: error 'Card requires items',
            lines:: std.length(c.items) + (if c.title == null then 0 else 1),
            html: {
              element: 'nav',
              attributes: { class: 'card' },
              children:
                (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                + [itemList { items:: c.items }],
            },
          };

          local column = {
            local c = self,
            cards:: error 'Column requires cards',
            html: {
              element: 'div',
              attributes: { class: 'list-column' },
              children: [card.html for card in c.cards],
            },
          };

          local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

          local distribute(cards, count) =
            local target = lineCount(cards) / count;
            std.foldl(
              function(columns, card)
                local last = columns[std.length(columns) - 1];
                if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                then columns + [[card]]
                else columns[:std.length(columns) - 1] + [last + [card]],
              cards,
              [[]]
            );

          {
            local c = self,
            items:: error 'List requires items',
            groups:: [],
            columns:: 1,
            style:: '',
            local cards =
              (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
              + [card { title:: group.title, items:: group.items } for group in c.groups],
            html: [
              { element: 'style', children: [style] },
              {
                element: 'aside',
                attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                children:
                  if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                  else [card.html for card in cards],
              },
            ],
          },
        table:
          local style = |||
            @scope (.table-card) {
              :scope.card {
                padding: 0.25em;
              }
              :scope {
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.5em;
              }
            }
            @scope (.table) {
              :scope {
                border-collapse: separate;
                border-spacing: 0;
                font-family: monospace;
              }
              th {
                color: var(--primary-color);
                font-weight: bold;
                padding: 0.3em 0.4em;
                cursor: pointer;
                user-select: none;
                white-space: nowrap;
              }
              th:hover {
                text-decoration: underline;
              }
              th.sort-asc::after {
                content: ' ↑';
              }
              th.sort-desc::after {
                content: ' ↓';
              }
              td {
                padding: 0;
                border-top: 2px solid transparent;
                border-bottom: 2px solid transparent;
              }
              td:first-child {
                border-left: 2px solid transparent;
              }
              td:last-child {
                border-right: 2px solid transparent;
              }
              td > * {
                display: block;
                box-sizing: border-box;
                height: 100%;
                padding: 0.3em 0.4em;
              }
              td > a {
                text-decoration: none;
                color: var(--on-background-color);
              }
              tbody tr:has(a):hover {
                background-color: var(--container-low-color);
              }
              tbody tr:has(a:focus) td {
                background-color: var(--container-low-color);
                border-color: var(--primary-color);
              }
              tbody tr:has(a:focus) td:first-child {
                border-radius: 0.8em 0 0 0.8em;
              }
              tbody tr:has(a:focus) td:last-child {
                border-radius: 0 0.8em 0.8em 0;
              }
              td > a:focus {
                outline: none;
              }
              td.empty {
                text-align: center;
                opacity: 0.6;
              }
            }
            @scope (.table-pagination) {
              :scope {
                display: flex;
                align-items: stretch;
                width: fit-content;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                overflow: hidden;
                background: var(--container-low-color);
                font-family: monospace;
              }
              a, span.disabled {
                display: flex;
                align-items: center;
                justify-content: center;
                line-height: 1;
                width: 2.6rem;
                height: 2.6rem;
                font-size: 1.4em;
                border-right: 1px solid var(--border-color);
                text-decoration: none;
                color: var(--on-background-color);
              }
              a:last-child, span.disabled:last-child {
                border-right: none;
              }
              a:hover {
                background-color: var(--background-color);
              }
              span.disabled {
                opacity: 0.4;
              }
            }
          |||;

          local sortScript = |||
            (function () {
              if (window.__tableSortBound) return;
              window.__tableSortBound = true;

              var observer = null;

              function headers(table) {
                return Array.prototype.slice.call(table.querySelectorAll('thead th'));
              }

              function cellText(row, i) {
                var td = row.children[i];
                return td ? td.textContent.trim() : '';
              }

              function compare(a, b) {
                var na = Number(a);
                var nb = Number(b);
                if (a !== '' && b !== '' && !isNaN(na) && !isNaN(nb)) return na - nb;
                return a.localeCompare(b);
              }

              function apply(table) {
                var ths = headers(table);
                ths.forEach(function (th) { th.classList.remove('sort-asc', 'sort-desc'); });
                var tbody = table.querySelector('tbody');
                if (!tbody || tbody.querySelector('td.empty')) return;
                var rows = Array.prototype.slice.call(tbody.querySelectorAll('tr'));
                rows.forEach(function (r, idx) { if (r.dataset.order === undefined) r.dataset.order = String(idx); });
                var key = window.hashParams.get('sort');
                var desc = window.hashParams.get('dir') === 'desc';
                var i = -1;
                ths.forEach(function (th, idx) { if (th.dataset.col === key) i = idx; });
                if (i >= 0) ths[i].classList.add(desc ? 'sort-desc' : 'sort-asc');
                rows.sort(function (a, b) {
                  if (i < 0) return Number(a.dataset.order) - Number(b.dataset.order);
                  var r = compare(cellText(a, i), cellText(b, i));
                  return desc ? -r : r;
                });
                rows.forEach(function (r) { tbody.appendChild(r); });
              }

              function applyAll() {
                if (observer) observer.disconnect();
                document.querySelectorAll('table.table').forEach(apply);
                if (observer) {
                  var target = document.getElementById('node') || document.body;
                  if (target) observer.observe(target, { childList: true, subtree: true });
                }
              }

              document.addEventListener('click', function (e) {
                var th = e.target.closest ? e.target.closest('th') : null;
                if (!th || !th.dataset.col) return;
                var table = th.closest('table.table');
                if (!table) return;
                var key = th.dataset.col;
                var curKey = window.hashParams.get('sort');
                var curDesc = window.hashParams.get('dir') === 'desc';
                if (curKey !== key) {
                  window.hashParams.set('sort', key);
                  window.hashParams.remove('dir');
                } else if (!curDesc) {
                  window.hashParams.set('dir', 'desc');
                } else {
                  window.hashParams.remove('sort');
                  window.hashParams.remove('dir');
                }
                applyAll();
              });

              function init() {
                observer = new MutationObserver(applyAll);
                applyAll();
              }

              if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
              else init();
            })();
          |||;

          local slug(label) = std.asciiLower(std.strReplace(std.toString(label), ' ', '-'));

          local cellText(item, col) =
            local val = std.get(item, col.key, null);
            if val == null then '' else std.toString(val);

          local rowHref(target) =
            if std.type(target) == 'object' && std.objectHasAll(target, '_queryPath')
            then target._queryPath
            else null;

          local cell = {
            local c = self,
            item:: error 'Cell requires item',
            col:: error 'Cell requires col',
            href:: null,
            first:: true,
            local text = cellText(c.item, c.col),
            html:
              if c.href == null then
                { element: 'span', children: [text] }
              else
                { element: 'a', attributes: { href: c.href } + (if c.first then {} else { tabindex: '-1' }), children: [text] },
          };

          local emptyRow = {
            local c = self,
            columnCount:: error 'EmptyRow requires columnCount',
            html: {
              element: 'tr',
              children: [{
                element: 'td',
                attributes: { class: 'empty', colspan: std.max(1, c.columnCount) },
                children: [{ element: 'span', children: ['No items'] }],
              }],
            },
          };

          local navLink = {
            local c = self,
            icon:: error 'NavLink requires icon',
            title:: error 'NavLink requires title',
            href:: null,
            html:
              if c.href == null then
                { element: 'span', attributes: { class: 'disabled', title: c.title }, children: [c.icon] }
              else
                { element: 'a', attributes: { href: c.href, title: c.title }, children: [c.icon] },
          };

          local paginationDirections = [
            { key: 'first', icon: '«', title: 'First page' },
            { key: 'prev', icon: '‹', title: 'Previous page' },
            { key: 'next', icon: '›', title: 'Next page' },
            { key: 'last', icon: '»', title: 'Last page' },
          ];

          local paginationNav = {
            local c = self,
            pagination:: null,
            local links = if c.pagination == null then {} else c.pagination,
            visible:: std.length(std.objectFields(links)) > 0,
            html: {
              element: 'div',
              attributes: { class: 'table-pagination' },
              children: [
                local target = std.get(links, dir.key, null);
                (navLink {
                   icon:: dir.icon,
                   title:: dir.title,
                   href:: if target == null then null else target._queryPath,
                 }).html
                for dir in paginationDirections
              ],
            },
          };

          {
            local c = self,
            items:: error 'Table requires items',
            columns:: [],
            rowLinks:: [],
            pagination:: null,
            params:: null,
            local rows = if std.isArray(c.items) then c.items else [],
            local nav = paginationNav { pagination:: c.pagination },
            html: [
              { element: 'style', children: [style] },
            ] + (if c.params != null && c.params.visible then [c.params] else []) + [
              {
                element: 'div',
                attributes: { class: 'card table-card' },
                children: [
                  {
                    element: 'table',
                    attributes: { class: 'table' },
                    children: [
                      {
                        element: 'thead',
                        children: [{
                          element: 'tr',
                          children: [
                            { element: 'th', attributes: { 'data-col': slug(col.label) }, children: [col.label] }
                            for col in c.columns
                          ],
                        }],
                      },
                      {
                        element: 'tbody',
                        children:
                          if std.length(rows) == 0 then [emptyRow { columnCount:: std.length(c.columns) }]
                          else [
                            local item = rows[r];
                            local href = rowHref(if r < std.length(c.rowLinks) then c.rowLinks[r] else null);
                            {
                              element: 'tr',
                              children: [
                                { element: 'td', children: [cell { item:: item, col:: c.columns[i], href:: href, first:: i == 0 }] }
                                for i in std.range(0, std.length(c.columns) - 1)
                              ],
                            }
                            for r in std.range(0, std.length(rows) - 1)
                          ],
                      },
                    ],
                  },
                ] + (if nav.visible then [nav.html] else []),
              },
              { element: 'script', children: [{ html: sortScript }] },
            ],
          },
        tree:
          local style = |||
            @scope (.tree) {
              :scope {
                font-family: monospace;
                display: block;
                overflow-x: auto;
                line-height: 1.3;
              }
              ul {
                list-style: none;
                margin: 0;
                padding: 0;
              }
              li {
                white-space: pre;
              }
              a {
                color: var(--primary-color);
              }
              a:hover {
                text-decoration: none;
              }
              .prefix {
                opacity: 0.4;
                user-select: none;
              }
              .detail {
                opacity: 0.55;
                margin-left: 0.75em;
                font-size: 0.85em;
              }
            }
          |||;

          local link = {
            local c = self,
            node:: error 'Link requires a node',
            html: {
              element: 'a',
              attributes: { href: c.node.link },
              children: [c.node.text],
            },
          };

          local rowsOf(nodes, indent, root) = std.flatMap(
            function(i)
              local node = nodes[i];
              local last = i == std.length(nodes) - 1;
              [{
                node: node,
                prefix: if root then '' else indent + (if last then '╰─ ' else '├─ '),
              }] + rowsOf(
                std.get(node, 'children', []),
                if root then '' else indent + (if last then '   ' else '│  '),
                false,
              ),
            std.range(0, std.length(nodes) - 1)
          );

          local row = {
            local c = self,
            prefix:: error 'Row requires a prefix',
            item:: error 'Row requires an item',
            html: {
              element: 'li',
              children: [
                { element: 'span', attributes: { class: 'prefix' }, children: [c.prefix] },
                c.item,
              ],
            },
          };

          local rowList = {
            local c = self,
            rows:: error 'RowList requires rows',
            item:: error 'RowList requires an item',
            html: {
              element: 'ul',
              children: [
                row { prefix:: r.prefix, item:: c.item { node:: r.node } }
                for r in c.rows
              ],
            },
          };

          {
            local c = self,
            nodes:: error 'Tree requires nodes',
            item:: link,
            html: [
              { element: 'style', children: [style] },
              {
                element: 'section',
                attributes: { class: 'tree card' },
                children: [rowList { rows:: rowsOf(c.nodes, '', true), item:: c.item }],
              },
            ],
          },
        yaml:
          local yaml = {
            local c = self,

            indent(depth)::
              std.join('', std.makeArray(depth * 2, function(_) ' ')),

            scalar(v)::
              if std.type(v) == 'null' then 'null'
              else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
              else if std.type(v) == 'object' then '{}'
              else if std.type(v) == 'array' then '[]'
              else '%s' % v,

            at(links, k)::
              if std.isObject(links) && std.isString(k) then std.get(links, k, null)
              else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
              else null,

            href(target)::
              if std.isString(target) then target
              else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
              else null,

            link(target, children, style)::
              local href = c.href(target);
              if href == null then { element: 'span', attributes: { style: style }, children: children }
              else { element: 'a', attributes: { href: href, style: style }, children: children },

            key(k, target)::
              c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

            value(v, target)::
              if c.href(target) == null then c.scalar(v)
              else c.link(target, [c.scalar(v)], 'color: inherit'),

            isMultiline(v)::
              std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

            leaf:: {
              local l = self,
              prefix:: [],
              data:: error 'leaf requires data',
              target:: null,
              depth:: 0,
              html:
                if !c.isMultiline(l.data) then
                  [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                else
                  local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                  local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                  local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                  [{ element: 'div', children: l.prefix + [indicator] }] + [
                    { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                    for line in lines
                  ],
            },

            isLeaf(value)::
              !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

            mapLeaves(value, fn, path=[])::
              if c.isLeaf(value) then fn(path, value)
              else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
              else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

            row(key, value, links, depth, bullet)::
              if !c.isLeaf(value) then
                [{ element: 'div', children: [
                  c.indent(depth),
                  bullet,
                  c.key(key, null),
                  ':',
                ] }] + c.children(value, links, depth + 1)
              else
                (c.leaf {
                   prefix:: [
                     c.indent(depth),
                     bullet,
                     c.key(key, c.at(links, 'key')),
                     ': ',
                   ],
                   data:: value,
                   target:: c.at(links, 'value'),
                   depth:: depth,
                 }).html,

            children(value, links, depth)::
              if std.type(value) == 'object' then
                std.flatMap(
                  function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                  std.objectKeysValues(value)
                )
              else
                std.flatMap(
                  function(i)
                    local item = value[i];
                    local itemLinks = c.at(links, i);
                    if std.type(item) == 'object' then
                      local kvs = std.objectKeysValues(item);
                      c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                      std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                    else
                      (c.leaf {
                         prefix:: [c.indent(depth), '- '],
                         data:: item,
                         target:: c.at(itemLinks, 'value'),
                         depth:: depth,
                       }).html,
                  std.range(0, std.length(value) - 1)
                ),
          };

          local style = |||
            .yaml {
              white-space: pre-wrap;
              word-break: break-all;
            }
            .yaml a {
              text-decoration: none;
            }
            .yaml a:hover {
              text-decoration: underline;
            }
          |||;

          {
            local c = self,
            data:: error 'Yaml requires data',
            embeddedLinks:: null,
            mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
            html: [
              { element: 'style', children: [style] },
              { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
            ],
          },
        page:
          local pageStyle = |||
            * {
              margin: 0;
              padding: 0;
            }
            :root {
              color-scheme: light dark;
              --primary-color: light-dark(#0451a5, #569cd6);
              --error-color: light-dark(#c62828, #f48771);
              --on-background-color: light-dark(
                color-mix(in srgb, var(--primary-color) 12%, black),
                color-mix(in srgb, var(--primary-color) 12%, white)
              );
              --background-color: light-dark(
                color-mix(in srgb, var(--primary-color) 3%, white),
                color-mix(in srgb, var(--primary-color) 8%, black)
              );
              --container-low-color: light-dark(
                color-mix(in srgb, var(--primary-color) 8%, white),
                color-mix(in srgb, var(--primary-color) 15%, black)
              );
              --border-color: light-dark(
                color-mix(in srgb, var(--primary-color) 20%, white),
                color-mix(in srgb, var(--primary-color) 30%, black)
              );
            }
            body {
              background-color: var(--background-color);
              color: var(--on-background-color);
              padding: 0.5em;
            }
            .card {
              display: inline-block;
              border: 1px solid var(--border-color);
              border-radius: 0.5em;
              padding: 0.75em;
            }
            .deck {
              display: contents;
            }
            .deck:has(.breadcrumbs),
            .deck:has(.card ~ .card),
            .deck:has(.list):has(.yaml) {
              display: inline-flex;
              flex-direction: column;
              align-items: flex-start;
              gap: 0.25em;
              border: 1px solid var(--border-color);
              border-radius: 0.5em;
              padding: 0.25em;
            }
          |||;

          local hashScript = |||
            (function () {
              if (window.hashParams) return;

              function read() {
                return new URLSearchParams(window.location.hash.slice(1));
              }

              function serialize(p) {
                var parts = [];
                p.forEach(function (value, key) {
                  parts.push(value === '' ? encodeURIComponent(key) : encodeURIComponent(key) + '=' + encodeURIComponent(value));
                });
                return parts.join('&');
              }

              function write(p) {
                var s = serialize(p);
                var base = window.location.pathname + window.location.search;
                history.replaceState(null, '', s ? base + '#' + s : base);
              }

              window.hashParams = {
                get: function (key) {
                  return read().get(key);
                },
                has: function (key) {
                  return read().has(key);
                },
                set: function (key, value) {
                  var p = read();
                  if (value === null || value === undefined) p.delete(key);
                  else p.set(key, value);
                  write(p);
                },
                remove: function (key) {
                  this.set(key, null);
                },
              };
            })();
          |||;
          local navScript = |||
            (function () {
              if (typeof HTMLElement === 'undefined') return;

              var GROUPS = [
                { key: 'breadcrumbs', title: 'breadcrumbs' },
                { key: 'links', title: 'links' },
                { key: 'table', title: 'table' },
              ];

              function scrapeItems() {
                var items = [];
                document.querySelectorAll('.breadcrumbs a[href]').forEach(function (a) {
                  var text = a.textContent.trim();
                  if (text) items.push({ text: text, link: a.href, group: 'breadcrumbs' });
                });
                document.querySelectorAll('.list a[href]').forEach(function (a) {
                  var text = a.textContent.trim();
                  if (text) items.push({ text: text, link: a.href, group: 'links' });
                });
                document.querySelectorAll('.table tbody tr').forEach(function (tr) {
                  var a = tr.querySelector('a[href]');
                  if (!a) return;
                  var text = Array.prototype.map
                    .call(tr.querySelectorAll('td'), function (td) { return td.textContent.trim(); })
                    .filter(Boolean)
                    .join('  ');
                  if (text) items.push({ text: text, link: a.href, group: 'table' });
                });
                return items;
              }

              function isBoundary(ch) {
                return ch === undefined || /[\s_\/\-.]/.test(ch);
              }

              function fuzzyScore(query, text) {
                if (!query) return 0;
                var q = query.toLowerCase();
                var t = text.toLowerCase();
                var score = 0;
                var qi = 0;
                var prev = -2;
                for (var ti = 0; ti < t.length && qi < q.length; ti++) {
                  if (t[ti] === q[qi]) {
                    score += ti === prev + 1 ? 3 : 1;
                    if (isBoundary(t[ti - 1])) score += 2;
                    prev = ti;
                    qi++;
                  }
                }
                return qi === q.length ? score : -1;
              }

              function rank(query, items) {
                if (!query) return items.slice();
                var scored = [];
                for (var i = 0; i < items.length; i++) {
                  var s = fuzzyScore(query, items[i].text);
                  if (s >= 0) scored.push({ item: items[i], score: s, index: i });
                }
                scored.sort(function (a, b) { return b.score - a.score || a.index - b.index; });
                return scored.map(function (e) { return e.item; });
              }

              var template = `
                <style>
                  :host { font-family: monospace; }
                  dialog {
                    border: 1px solid var(--border-color);
                    border-radius: 0.5em;
                    background: var(--background-color);
                    color: var(--on-background-color);
                    padding: 0;
                    width: min(90vw, 42em);
                    margin-top: 12vh;
                    box-shadow: 0 0.5em 2em rgba(0, 0, 0, 0.35);
                  }
                  dialog::backdrop { background: rgba(0, 0, 0, 0.4); }
                  input {
                    width: 100%;
                    box-sizing: border-box;
                    font: inherit;
                    padding: 0.6em 0.75em;
                    border: none;
                    border-bottom: 1px solid var(--border-color);
                    background: transparent;
                    color: inherit;
                    outline: none;
                  }
                  ul { list-style: none; margin: 0; padding: 0.25em; max-height: 50vh; overflow-y: auto; }
                  li {
                    padding: 0.35em 0.5em;
                    border-radius: 0.25em;
                    cursor: pointer;
                    white-space: nowrap;
                    overflow: hidden;
                    text-overflow: ellipsis;
                  }
                  li.selected { background: var(--container-low-color); }
                  li.empty { opacity: 0.6; cursor: default; }
                  li.group {
                    cursor: default;
                    padding: 0.5em 0.5em 0.15em;
                    opacity: 0.5;
                    font-size: 0.85em;
                    text-transform: uppercase;
                    letter-spacing: 0.05em;
                  }
                  li.group:first-child { padding-top: 0.15em; }
                </style>
                <dialog part="modal">
                  <input type="text" autocomplete="off" spellcheck="false" placeholder="Jump to…" />
                  <ul></ul>
                </dialog>
              `;

              class QuickNav extends HTMLElement {
                connectedCallback() {
                  if (!this.shadowRoot) this.attachShadow({ mode: 'open' });
                  this.shadowRoot.innerHTML = template;
                  this.modal = this.shadowRoot.querySelector('dialog');
                  this.input = this.shadowRoot.querySelector('input');
                  this.results = this.shadowRoot.querySelector('ul');
                  this.items = [];
                  this.matches = [];
                  this.itemEls = [];
                  this.selected = 0;

                  this.input.addEventListener('input', function () {
                    this.selected = 0;
                    this.render();
                  }.bind(this));

                  this.modal.addEventListener('keydown', this.onKeydown.bind(this));
                  this.modal.addEventListener('click', function (e) {
                    if (e.target === this.modal) this.closeModal();
                  }.bind(this));
                  this.modal.addEventListener('close', function () {
                    window.hashParams.remove('quick-nav');
                  });

                  if (!window.__quickNavBound) {
                    window.__quickNavBound = true;
                    document.addEventListener('keydown', function (e) {
                      if (e.key !== '/' || e.metaKey || e.ctrlKey || e.altKey) return;
                      var el = document.activeElement;
                      while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
                      var tag = el && el.tagName;
                      if (tag === 'INPUT' || tag === 'TEXTAREA' || (el && el.isContentEditable)) return;
                      var nav = document.querySelector('quick-nav');
                      if (nav && !nav.isOpen()) {
                        e.preventDefault();
                        nav.openModal();
                      }
                    }, true);
                  }

                  if (window.hashParams.has('quick-nav')) {
                    requestAnimationFrame(function () { this.openModal(); }.bind(this));
                  }
                }

                isOpen() {
                  return !!(this.modal && this.modal.open);
                }

                openModal() {
                  this.items = scrapeItems();
                  this.input.value = '';
                  this.selected = 0;
                  this.render();
                  this.modal.showModal();
                  this.input.focus();
                  window.hashParams.set('quick-nav', '');
                }

                closeModal() {
                  if (this.modal.open) this.modal.close();
                }

                onKeydown(e) {
                  if (e.key === 'ArrowDown') {
                    e.preventDefault();
                    this.move(1);
                  } else if (e.key === 'ArrowUp') {
                    e.preventDefault();
                    this.move(-1);
                  } else if (e.key === 'Enter') {
                    e.preventDefault();
                    this.choose(e.shiftKey);
                  }
                }

                move(delta) {
                  if (this.matches.length === 0) return;
                  this.selected = (this.selected + delta + this.matches.length) % this.matches.length;
                  this.highlight();
                }

                choose(keepOpen) {
                  var match = this.matches[this.selected];
                  if (!match) return;
                  window.hashParams.remove('quick-nav');
                  var url = new URL(match.link, window.location.href);
                  url.hash = keepOpen ? 'quick-nav' : '';
                  window.location.href = url.toString();
                }

                highlight() {
                  for (var i = 0; i < this.itemEls.length; i++) {
                    var on = i === this.selected;
                    this.itemEls[i].classList.toggle('selected', on);
                    if (on) this.itemEls[i].scrollIntoView({ block: 'nearest' });
                  }
                }

                render() {
                  var self = this;
                  var ranked = rank(this.input.value.trim(), this.items);
                  this.results.innerHTML = '';
                  this.matches = [];
                  this.itemEls = [];

                  GROUPS.forEach(function (group) {
                    var groupItems = ranked.filter(function (m) { return m.group === group.key; });
                    if (groupItems.length === 0) return;
                    var header = document.createElement('li');
                    header.className = 'group';
                    header.textContent = group.title;
                    self.results.appendChild(header);
                    groupItems.forEach(function (match) {
                      var index = self.matches.length;
                      self.matches.push(match);
                      var li = document.createElement('li');
                      li.textContent = match.text;
                      if (index === self.selected) li.classList.add('selected');
                      li.addEventListener('mousemove', function () {
                        self.selected = index;
                        self.highlight();
                      });
                      li.addEventListener('click', function () {
                        self.selected = index;
                        self.choose();
                      });
                      self.results.appendChild(li);
                      self.itemEls.push(li);
                    });
                  });

                  if (this.matches.length === 0) {
                    var empty = document.createElement('li');
                    empty.className = 'empty';
                    empty.textContent = 'No matches';
                    this.results.appendChild(empty);
                  }
                }
              }

              if (!customElements.get('quick-nav')) customElements.define('quick-nav', QuickNav);
            })();
          |||;

          {
            local c = self,
            fragment:: error 'HtmlPage requires a fragment',
            breadcrumbs:: { html: [] },
            html: [
              { doctype: 'html' },
              {
                element: 'html',
                children: [
                  {
                    element: 'head',
                    children: [
                      { element: 'style', children: [pageStyle] },
                      { element: 'script', children: [{ html: hashScript }] },
                    ],
                  },
                  {
                    element: 'body',
                    children: [
                      { element: 'div', attributes: { class: 'deck' }, children: [c.breadcrumbs, c.fragment] },
                      { element: 'quick-nav' },
                      { element: 'script', children: [{ html: navScript }] },
                    ],
                  },
                ],
              },
            ],
          },
        resource:
          local list =
            local style = |||
              @scope (.list) {
                :scope {
                  font-family: monospace;
                  display: inline-flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
                a {
                  color: var(--primary-color);
                  border-radius: 0.5em;
                }
                a:hover {
                  text-decoration: none;
                }
                a:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                ul {
                  list-style: none;
                  margin: 0;
                  padding: 0;
                }
                :scope.columns {
                  flex-direction: row;
                  flex-wrap: wrap;
                  align-items: flex-start;
                }
                .list-column {
                  display: flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
              }
            |||;

            local itemList = {
              local c = self,
              items:: error 'ItemList requires items',
              html: {
                element: 'ul',
                children: [
                  {
                    element: 'li',
                    children: [{
                      element: 'a',
                      attributes: { href: item.link } + (
                        if std.get(item, 'external', false)
                        then { target: '_blank', rel: 'noopener noreferrer' }
                        else {}
                      ),
                      children: [item.text],
                    }],
                  }
                  for item in c.items
                ],
              },
            };

            local card = {
              local c = self,
              title:: null,
              items:: error 'Card requires items',
              lines:: std.length(c.items) + (if c.title == null then 0 else 1),
              html: {
                element: 'nav',
                attributes: { class: 'card' },
                children:
                  (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                  + [itemList { items:: c.items }],
              },
            };

            local column = {
              local c = self,
              cards:: error 'Column requires cards',
              html: {
                element: 'div',
                attributes: { class: 'list-column' },
                children: [card.html for card in c.cards],
              },
            };

            local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

            local distribute(cards, count) =
              local target = lineCount(cards) / count;
              std.foldl(
                function(columns, card)
                  local last = columns[std.length(columns) - 1];
                  if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                  then columns + [[card]]
                  else columns[:std.length(columns) - 1] + [last + [card]],
                cards,
                [[]]
              );

            {
              local c = self,
              items:: error 'List requires items',
              groups:: [],
              columns:: 1,
              style:: '',
              local cards =
                (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
                + [card { title:: group.title, items:: group.items } for group in c.groups],
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'aside',
                  attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                  children:
                    if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                    else [card.html for card in cards],
                },
              ],
            };
          local yaml =
            local yaml = {
              local c = self,

              indent(depth)::
                std.join('', std.makeArray(depth * 2, function(_) ' ')),

              scalar(v)::
                if std.type(v) == 'null' then 'null'
                else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
                else if std.type(v) == 'object' then '{}'
                else if std.type(v) == 'array' then '[]'
                else '%s' % v,

              at(links, k)::
                if std.isObject(links) && std.isString(k) then std.get(links, k, null)
                else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
                else null,

              href(target)::
                if std.isString(target) then target
                else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
                else null,

              link(target, children, style)::
                local href = c.href(target);
                if href == null then { element: 'span', attributes: { style: style }, children: children }
                else { element: 'a', attributes: { href: href, style: style }, children: children },

              key(k, target)::
                c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

              value(v, target)::
                if c.href(target) == null then c.scalar(v)
                else c.link(target, [c.scalar(v)], 'color: inherit'),

              isMultiline(v)::
                std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

              leaf:: {
                local l = self,
                prefix:: [],
                data:: error 'leaf requires data',
                target:: null,
                depth:: 0,
                html:
                  if !c.isMultiline(l.data) then
                    [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                  else
                    local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                    local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                    local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                    [{ element: 'div', children: l.prefix + [indicator] }] + [
                      { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                      for line in lines
                    ],
              },

              isLeaf(value)::
                !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

              mapLeaves(value, fn, path=[])::
                if c.isLeaf(value) then fn(path, value)
                else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
                else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

              row(key, value, links, depth, bullet)::
                if !c.isLeaf(value) then
                  [{ element: 'div', children: [
                    c.indent(depth),
                    bullet,
                    c.key(key, null),
                    ':',
                  ] }] + c.children(value, links, depth + 1)
                else
                  (c.leaf {
                     prefix:: [
                       c.indent(depth),
                       bullet,
                       c.key(key, c.at(links, 'key')),
                       ': ',
                     ],
                     data:: value,
                     target:: c.at(links, 'value'),
                     depth:: depth,
                   }).html,

              children(value, links, depth)::
                if std.type(value) == 'object' then
                  std.flatMap(
                    function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                    std.objectKeysValues(value)
                  )
                else
                  std.flatMap(
                    function(i)
                      local item = value[i];
                      local itemLinks = c.at(links, i);
                      if std.type(item) == 'object' then
                        local kvs = std.objectKeysValues(item);
                        c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                        std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                      else
                        (c.leaf {
                           prefix:: [c.indent(depth), '- '],
                           data:: item,
                           target:: c.at(itemLinks, 'value'),
                           depth:: depth,
                         }).html,
                    std.range(0, std.length(value) - 1)
                  ),
            };

            local style = |||
              .yaml {
                white-space: pre-wrap;
                word-break: break-all;
              }
              .yaml a {
                text-decoration: none;
              }
              .yaml a:hover {
                text-decoration: underline;
              }
            |||;

            {
              local c = self,
              data:: error 'Yaml requires data',
              embeddedLinks:: null,
              mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
              html: [
                { element: 'style', children: [style] },
                { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
              ],
            };

          local style = |||
            .resource {
              display: flex;
              flex-wrap: wrap;
              align-items: flex-start;
              gap: 0.25em;
            }
            .resource > .yaml,
            .resource > .tree {
              flex: 1 1 0;
              min-width: 0;
            }
            .resource.stacked {
              flex-direction: column;
              flex-wrap: nowrap;
            }
            .resource.stacked > .yaml,
            .resource.stacked > .tree {
              flex: none;
            }
          |||;

          {
            local c = self,
            data:: error 'Resource requires data',
            content:: yaml { data:: c.data },
            items:: [],
            groups:: [],
            columns:: 1,
            stacked:: false,
            local links =
              if std.length(c.items) > 0 || std.length(c.groups) > 0 then
                [list { items:: c.items, groups:: c.groups, columns:: c.columns, style:: ' min-width: 8em;' }]
              else [],
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: if c.stacked then 'resource stacked' else 'resource' },
                children: if c.stacked then [c.content] + links else links + [c.content],
              },
            ],
          },
        failure:
          local style = |||
            @scope (.failure-card) {
              :scope.card {
                display: inline-flex;
                flex-direction: column;
                gap: 0.5em;
                padding: 0.75em 1em;
                border-color: var(--error-color);
                font-family: monospace;
              }
              .failure-title {
                margin: 0;
                color: var(--error-color);
                font-weight: bold;
              }
              .failure-message {
                margin: 0;
                white-space: pre-wrap;
                overflow-wrap: anywhere;
              }
            }
          |||;

          {
            local c = self,
            failure:: error 'Failure requires failure',
            local code = std.get(c.failure, 'code', null),
            local reason = std.get(c.failure, 'reason', null),
            local message = std.get(c.failure, 'message', null),
            local title = std.join(' ', [std.toString(part) for part in [code, reason] if part != null && part != '']),
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: 'card failure-card', role: 'alert' },
                children: [
                  { element: 'p', attributes: { class: 'failure-title' }, children: [if title == '' then 'Failure' else title] },
                ] + (
                  if message == null || message == '' then []
                  else [{ element: 'p', attributes: { class: 'failure-message' }, children: [std.toString(message)] }]
                ),
              },
            ],
          },
        breadcrumbs:
          local isVar(seg) = std.length(seg) > 0 && seg[0] == '$';
          local varName(seg) = std.substr(seg, 1, std.length(seg) - 1);
          local varValue(node, name) =
            if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else std.get(node, name, '');

          local style = |||
            @scope (.breadcrumbs) {
              :scope {
                font-family: monospace;
                display: flex;
                flex-wrap: wrap;
                align-items: center;
                gap: 0.4em;
                width: fit-content;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.5em 0.75em;
              }
              a {
                color: var(--primary-color);
                text-decoration: none;
                border-radius: 0.5em;
              }
              a:hover {
                text-decoration: underline;
              }
              a:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .key {
                opacity: 0.55;
              }
              .sep {
                opacity: 0.4;
              }
              .current {
                color: var(--on-background-color);
              }
            }
          |||;

          local crumbInner = {
            local c = self,
            name:: null,
            value:: error 'crumbInner requires value',
            html:
              if c.name == null then [c.value]
              else [{ element: 'span', attributes: { class: 'key' }, children: [c.name + '/'] }, c.value],
          };

          {
            local c = self,
            pathTemplate:: [],
            node:: {},
            local crumbs =
              std.foldl(
                function(acc, seg)
                  local entry =
                    if isVar(seg) then
                      local v = varName(seg);
                      local val = std.toString(varValue(c.node, v));
                      { url: acc.url + '/' + v + '/' + val, name: v, value: val }
                    else
                      { url: acc.url + '/' + seg, name: null, value: seg };
                  {
                    url: entry.url,
                    crumbs: acc.crumbs + [{ name: entry.name, value: entry.value, queryPath: entry.url }],
                  },
                c.pathTemplate,
                { url: '/root', crumbs: [{ name: null, value: 'root', queryPath: '/root' }] }
              ).crumbs,
            html:
              if std.length(c.pathTemplate) == 0 then []
              else [
                { element: 'style', children: [style] },
                {
                  element: 'nav',
                  attributes: { class: 'breadcrumbs' },
                  children: std.flattenArrays([
                    (if i > 0 then [{ element: 'span', attributes: { class: 'sep' }, children: ['›'] }] else []) +
                    [
                      if i == std.length(crumbs) - 1
                      then { element: 'span', attributes: { class: 'current' }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] }
                      else { element: 'a', attributes: { href: crumbs[i].queryPath }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] },
                    ]
                    for i in std.range(0, std.length(crumbs) - 1)
                  ]),
                },
              ],
          },
        action:
          local controlsLib =
            local text(value) = if value == null then null else std.toString(value);

            local option = {
              local c = self,
              value:: error 'option requires a value',
              selected:: false,
              html: {
                element: 'option',
                attributes: { value: c.value, selected: c.selected },
                children: [c.value],
              },
            };

            local numberControl = {
              local c = self,
              name:: error 'numberControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
              },
            };

            local textControl = {
              local c = self,
              name:: error 'textControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'text', name: c.name, value: c.value },
              },
            };

            local selectControl = {
              local c = self,
              name:: error 'selectControl requires a name',
              options:: error 'selectControl requires options',
              value:: null,
              local current = if c.value == null then '' else std.toString(c.value),
              html: {
                element: 'select',
                attributes: { name: c.name },
                children: [
                  option { value:: v, selected:: v == current }
                  for v in [''] + c.options
                ],
              },
            };

            local multiSelectControl = {
              local c = self,
              name:: error 'multiSelectControl requires a name',
              options:: error 'multiSelectControl requires options',
              value:: null,
              local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
              html: {
                element: 'select',
                attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                children: [
                  option { value:: v, selected:: std.member(current, v) }
                  for v in c.options
                ],
              },
            };

            local repeatedTextControl = {
              local c = self,
              name:: error 'repeatedTextControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
              ],
            };

            local hiddenControl = {
              local c = self,
              name:: error 'hiddenControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
              ],
            };

            local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

            local itemSpec(spec) =
              local items = std.get(spec, 'items', 'string');
              if std.isObject(items) then items else { type: items };

            local scalarTypes = ['number', 'string', 'boolean'];

            local scalarControl = {
              local c = self,
              spec:: error 'scalarControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(c.spec),
              html:
                if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                else (textControl { name:: c.name, value:: c.value }).html,
            };

            local arrayControl = {
              local c = self,
              spec:: error 'arrayControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(itemSpec(c.spec)),
              html:
                if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                else (repeatedTextControl { name:: c.name, value:: c.value }).html,
            };

            {
              scalarTypes: scalarTypes,
              scalarControl: scalarControl,
              arrayControl: arrayControl,
              hiddenControl: hiddenControl,
            };
          local script = |||
            function isDirty(controls) {
              return Array.prototype.some.call(controls, function (control) {
                if (control.options) {
                  const defaultIndex = Array.prototype.findIndex.call(control.options, function (option) {
                    return option.defaultSelected;
                  });
                  return control.selectedIndex !== Math.max(defaultIndex, 0);
                }
                return control.value !== control.defaultValue;
              });
            }

            if (typeof HTMLElement !== 'undefined') {
              class ActionCard extends HTMLElement {
                connectedCallback() {
                  this.update = this.update.bind(this);
                  this.addEventListener('input', this.update);
                  this.addEventListener('change', this.update);
                  window.addEventListener('pageshow', this.update);
                  this.update();
                }

                disconnectedCallback() {
                  window.removeEventListener('pageshow', this.update);
                }

                update() {
                  const apply = this.querySelector('form.apply button');
                  if (!apply) return;
                  apply.disabled = isDirty(this.querySelectorAll('form.params input, form.params select'));
                }
              }

              if (!customElements.get('action-card')) customElements.define('action-card', ActionCard);
            }

            if (typeof module !== 'undefined' && module.exports) {
              module.exports = { isDirty };
            }
          |||;

          local style = |||
            @scope (.action) {
              :scope {
                font-family: monospace;
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.75em;
                padding: 0.5em;
              }
              p {
                margin: 0;
              }
              form {
                margin: 0;
              }
              form.params {
                display: flex;
                flex-direction: column;
                gap: 0.5em;
              }
              label {
                display: flex;
                align-items: baseline;
                gap: 0.75em;
              }
              input, select {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 0.6em;
              }
              input:focus, select:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .issue {
                color: var(--error-color);
              }
              .issue.hint {
                color: inherit;
                opacity: 0.6;
              }
              .planned {
                opacity: 0.6;
              }
              .buttons {
                display: flex;
                gap: 0.5em;
                align-self: flex-end;
              }
              button {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.4em 1em;
                cursor: pointer;
              }
              button:hover {
                color: var(--primary-color);
                border-color: var(--primary-color);
              }
              button:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              button:disabled {
                opacity: 0.4;
                cursor: not-allowed;
              }
              button:disabled:hover {
                color: var(--on-background-color);
                border-color: var(--border-color);
              }
            }
          |||;

          local paramsFormId = 'action-params';

          local planned = {
            local c = self,
            at:: error 'planned requires at',
            html: {
              element: 'p',
              attributes: { class: 'planned' },
              children: [
                'Planned ',
                { element: 'time', attributes: { datetime: c.at }, children: [std.strReplace(std.substr(c.at, 0, 19), 'T', ' ')] },
              ],
            },
          };

          local issue = {
            local c = self,
            message:: error 'issue requires a message',
            hint:: false,
            html: {
              element: 'p',
              attributes: { class: if c.hint then 'issue hint' else 'issue' },
              children: [c.message],
            },
          };

          local field = {
            local c = self,
            spec:: error 'field requires a spec',
            params:: {},
            initialValues:: {},
            issues:: [],
            local name = c.spec.name,
            local present = std.objectHas(c.params, name),
            local initial = std.objectHas(c.initialValues, name),
            local value = if present then c.params[name] else if initial then c.initialValues[name] else null,
            html:
              if std.member(controlsLib.scalarTypes, c.spec.type) then [{
                element: 'label',
                children: [
                  { element: 'span', children: [name] },
                  controlsLib.scalarControl { spec:: c.spec, value:: value },
                ],
              }] + [
                issue { message:: i.message, hint:: !present }
                for i in c.issues
                if present || !initial
              ]
              else controlsLib.hiddenControl { name:: name, value:: value },
          };

          local paramsForm = {
            local c = self,
            paramSpecs:: [],
            params:: {},
            initialValues:: {},
            issues:: [],
            html: {
              element: 'form',
              attributes: { id: paramsFormId, class: 'params', method: 'get', autocomplete: 'off' },
              children: [
                field {
                  spec:: spec,
                  params:: c.params,
                  initialValues:: c.initialValues,
                  issues:: [i for i in c.issues if std.get(i, 'param', null) == spec.name],
                }
                for spec in c.paramSpecs
              ],
            },
          };

          local planButton = {
            html: {
              element: 'button',
              attributes: { type: 'submit', form: paramsFormId },
              children: ['Plan'],
            },
          };

          local applyForm = {
            local c = self,
            evaluationId:: error 'applyForm requires an evaluationId',
            label:: 'Apply',
            html: {
              element: 'form',
              attributes: { class: 'apply', method: 'post', action: '/exec' },
              children: [
                { element: 'input', attributes: { type: 'hidden', name: 'evaluationId', value: c.evaluationId } },
                { element: 'button', attributes: { type: 'submit' }, children: [c.label] },
              ],
            },
          };

          {
            local c = self,
            evaluationId:: error 'Action requires an evaluationId',
            evaluatedAt:: '',
            summary:: '',
            label:: 'Apply',
            paramSpecs:: [],
            params:: {},
            initialValues:: {},
            action:: null,
            local hasParams = std.length(c.paramSpecs) > 0,
            local issues = if c.action != null && std.objectHas(c.action, 'issues') then c.action.issues else [],
            local applicable = c.action != null && !std.objectHas(c.action, 'issues'),
            local paramNames = [spec.name for spec in c.paramSpecs if std.member(controlsLib.scalarTypes, spec.type)],
            local formIssues = [i for i in issues if !std.member(paramNames, std.get(i, 'param', null))],
            html: [
              { element: 'style', children: [style] },
            ] + (if hasParams then [{ element: 'script', children: [{ html: script }] }] else []) + [
              {
                element: 'action-card',
                attributes: { class: 'action card' },
                children:
                  (if c.summary != '' then [{ element: 'p', children: [c.summary] }] else []) +
                  (if c.evaluatedAt != '' then [planned { at:: c.evaluatedAt }] else []) +
                  [
                    issue { message:: if std.objectHas(i, 'param') then '%s: %s' % [i.param, i.message] else i.message }
                    for i in formIssues
                  ] +
                  (if hasParams then [paramsForm { paramSpecs:: c.paramSpecs, params:: c.params, initialValues:: c.initialValues, issues:: issues }] else []) +
                  [{
                    element: 'div',
                    attributes: { class: 'buttons' },
                    children:
                      (if hasParams then [planButton] else []) +
                      (if applicable then [applyForm { evaluationId:: c.evaluationId, label:: c.label }] else []),
                  }],
              },
            ],
          },
        params:
          local controlsLib =
            local text(value) = if value == null then null else std.toString(value);

            local option = {
              local c = self,
              value:: error 'option requires a value',
              selected:: false,
              html: {
                element: 'option',
                attributes: { value: c.value, selected: c.selected },
                children: [c.value],
              },
            };

            local numberControl = {
              local c = self,
              name:: error 'numberControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
              },
            };

            local textControl = {
              local c = self,
              name:: error 'textControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'text', name: c.name, value: c.value },
              },
            };

            local selectControl = {
              local c = self,
              name:: error 'selectControl requires a name',
              options:: error 'selectControl requires options',
              value:: null,
              local current = if c.value == null then '' else std.toString(c.value),
              html: {
                element: 'select',
                attributes: { name: c.name },
                children: [
                  option { value:: v, selected:: v == current }
                  for v in [''] + c.options
                ],
              },
            };

            local multiSelectControl = {
              local c = self,
              name:: error 'multiSelectControl requires a name',
              options:: error 'multiSelectControl requires options',
              value:: null,
              local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
              html: {
                element: 'select',
                attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                children: [
                  option { value:: v, selected:: std.member(current, v) }
                  for v in c.options
                ],
              },
            };

            local repeatedTextControl = {
              local c = self,
              name:: error 'repeatedTextControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
              ],
            };

            local hiddenControl = {
              local c = self,
              name:: error 'hiddenControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
              ],
            };

            local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

            local itemSpec(spec) =
              local items = std.get(spec, 'items', 'string');
              if std.isObject(items) then items else { type: items };

            local scalarTypes = ['number', 'string', 'boolean'];

            local scalarControl = {
              local c = self,
              spec:: error 'scalarControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(c.spec),
              html:
                if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                else (textControl { name:: c.name, value:: c.value }).html,
            };

            local arrayControl = {
              local c = self,
              spec:: error 'arrayControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(itemSpec(c.spec)),
              html:
                if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                else (repeatedTextControl { name:: c.name, value:: c.value }).html,
            };

            {
              scalarTypes: scalarTypes,
              scalarControl: scalarControl,
              arrayControl: arrayControl,
              hiddenControl: hiddenControl,
            };

          local style = |||
            @scope (.table-params) {
              :scope.card {
                padding: 0.25em;
              }
              :scope {
                font-family: monospace;
              }
              summary {
                cursor: pointer;
                color: var(--primary-color);
                padding: 0.3em 0.4em;
                user-select: none;
              }
              form {
                display: flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.75em;
                margin: 0;
                padding: 0.3em 0.4em 0.6em;
              }
              .group {
                display: flex;
                flex-direction: column;
                gap: 0.3em;
              }
              .group-title {
                opacity: 0.6;
              }
              .fields {
                display: flex;
                flex-wrap: wrap;
                align-items: flex-end;
                gap: 0.5em 1em;
              }
              label {
                display: flex;
                flex-direction: column;
                gap: 0.2em;
              }
              .values {
                display: flex;
                flex-direction: column;
                gap: 0.2em;
              }
              input, select {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 0.6em;
              }
              input:focus, select:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .buttons {
                display: flex;
                align-items: center;
                gap: 0.75em;
              }
              button {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 1em;
                cursor: pointer;
              }
              button:hover, button:focus {
                color: var(--primary-color);
                border-color: var(--primary-color);
              }
              a {
                color: var(--primary-color);
              }
            }
          |||;

          local isSet(value) = value != null && value != '' && value != [];

          local roleOf(spec) = std.get(spec, 'role', null);

          local field = {
            local c = self,
            spec:: error 'field requires a spec',
            value:: null,
            html: {
              element: 'label',
              children: [
                { element: 'span', children: [c.spec.name] },
                if c.spec.type == 'array' then {
                  element: 'div',
                  attributes: { class: 'values' },
                  children: [controlsLib.arrayControl { spec:: c.spec, value:: c.value }],
                }
                else controlsLib.scalarControl { spec:: c.spec, value:: c.value },
              ],
            },
          };

          local group = {
            local c = self,
            title:: error 'group requires a title',
            specs:: error 'group requires specs',
            params:: {},
            html: {
              element: 'div',
              attributes: { class: 'group' },
              children: [
                { element: 'span', attributes: { class: 'group-title' }, children: [c.title] },
                {
                  element: 'div',
                  attributes: { class: 'fields' },
                  children: [field { spec:: spec, value:: std.get(c.params, spec.name, null) } for spec in c.specs],
                },
              ],
            },
          };

          local clearLink = {
            local c = self,
            href:: error 'clearLink requires an href',
            html: { element: 'a', attributes: { href: c.href }, children: ['Clear'] },
          };

          {
            local c = self,
            paramSpecs:: [],
            params:: {},
            clearHref:: null,
            open:: true,
            local filterSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'filter'],
            local sortSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'sort'],
            local keptSpecs = [spec for spec in c.paramSpecs if !std.member(['filter', 'sort', 'pagination'], roleOf(spec))],
            local active = std.length([spec for spec in filterSpecs + sortSpecs if isSet(std.get(c.params, spec.name, null))]),
            local hasFilters = std.length(filterSpecs) > 0,
            local hasSort = std.length(sortSpecs) > 0,
            local title = if hasFilters && hasSort then 'Filter & sort' else if hasFilters then 'Filter' else 'Sort',
            visible:: hasFilters || hasSort,
            html: [
              { element: 'style', children: [style] },
              {
                element: 'details',
                attributes: { class: 'card table-params', open: c.open || active > 0 },
                children: [
                  { element: 'summary', children: [title + (if active > 0 then ' (%d)' % active else '')] },
                  {
                    element: 'form',
                    attributes: { method: 'get' },
                    children:
                      (if hasFilters then [group { title:: 'Filter', specs:: filterSpecs, params:: c.params }] else []) +
                      (if hasSort then [group { title:: 'Sort', specs:: sortSpecs, params:: c.params }] else []) +
                      [controlsLib.hiddenControl { name:: spec.name, value:: std.get(c.params, spec.name, null) } for spec in keptSpecs] +
                      [{
                        element: 'div',
                        attributes: { class: 'buttons' },
                        children:
                          [{ element: 'button', attributes: { type: 'submit' }, children: ['Apply'] }] +
                          (if active > 0 && c.clearHref != null then [clearLink { href:: c.clearHref }] else []),
                      }],
                  },
                ],
              },
            ],
          },
      };
      local html = {
        manifestHtml(tree): std.native('invoke:html')('manifestHtml', [tree]),
      };

      local isNode(value) =
        std.type(value) == 'object' && std.objectHas(value, '_node') && std.objectHasAll(value, '_queryPath');

      local collectNeighbors(obj, textPrefix='', exclude=[], linkStrings=false, parent=[]) =
        std.flatMap(
          function(k)
            if std.member(exclude, k) || std.substr(k, 0, 1) == '_' then []
            else
              local value = obj[k];
              local textPath = if textPrefix == '' then k else '%s/%s' % [textPrefix, k];
              if isNode(value) then [{ link: value._queryPath, text: textPath, name:: k, parent:: parent }]
              else if std.type(value) == 'object' then collectNeighbors(value, textPath, exclude, linkStrings, parent + [k])
              else if linkStrings && std.type(value) == 'string' then [{ link: value, text: textPath, external: true, name:: k, parent:: parent }]
              else [],
          std.objectFields(obj)
        );

      local linksItems(obj) =
        local links = std.get(obj, 'links', {});
        if std.type(links) != 'object' then []
        else std.flatMap(
          function(k)
            local value = links[k];
            if isNode(value) then [{ link: value._queryPath, text: k }]
            else if std.type(value) == 'string' then [{ link: value, text: k, external: true }]
            else [],
          std.objectFields(links)
        );

      local filterItems(obj, title, items) =
        local hidden = std.get(std.get(std.get(obj, 'list', {}), 'hiddenItems', {}), title, []);
        [item for item in items if !std.member(hidden, item.text)];

      local groupByParent(prefix, items) =
        if std.all([std.length(item.parent) == 0 for item in items]) then [{ title: prefix, items: items }]
        else
          local titleOf(item) = std.join('/', [prefix] + item.parent);
          [
            { title: title, items: [item { text: item.name } for item in items if titleOf(item) == title] }
            for title in std.set([titleOf(item) for item in items])
          ];

      local linksGroups(obj) =
        local links = std.get(obj, 'links', {});
        if std.type(links) != 'object' then []
        else std.flatMap(
          function(k)
            local value = links[k];
            if std.type(value) == 'object' && !isNode(value) then [
              group
              for parent in groupByParent(k, collectNeighbors(value, linkStrings=true))
              for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
            ]
            else [],
          std.objectFields(links)
        );

      local curatedLinks(obj) =
        std.set([
          item.link
          for item in linksItems(obj) + std.flatMap(function(group) group.items, linksGroups(obj))
        ]);

      local neighborKeys(obj) = [
        k
        for k in std.objectFields(obj)
        if !std.member(['data', '_view', 'links'], k) && std.substr(k, 0, 1) != '_' && std.type(obj[k]) == 'object'
      ];

      local nodeGroupsSpec(obj) = std.get(std.get(obj, 'list', {}), 'nodeGroups', {});

      local nodeGroupedKeys(obj) =
        local spec = nodeGroupsSpec(obj);
        std.set(std.flattenArrays([spec[title] for title in std.objectFields(spec)]));

      local neighborItems(obj) =
        local curated = curatedLinks(obj);
        local grouped = nodeGroupedKeys(obj);
        filterItems(obj, '', [
          { link: obj[k]._queryPath, text: k }
          for k in neighborKeys(obj)
          if isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated) && !std.setMember(k, grouped)
        ] + linksItems(obj));

      local nodeGroups(obj) =
        local spec = nodeGroupsSpec(obj);
        local curated = curatedLinks(obj);
        [
          group
          for title in std.objectFields(spec)
          for group in [{
            title: title,
            items: filterItems(obj, title, [
              { link: obj[k]._queryPath, text: k }
              for k in spec[title]
              if std.objectHas(obj, k) && isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated)
            ]),
          }]
          if std.length(group.items) > 0
        ];

      local childGroups(obj) =
        local curated = curatedLinks(obj);
        [
          group
          for k in neighborKeys(obj)
          if !isNode(obj[k])
          for parent in groupByParent(k, [item for item in collectNeighbors(obj[k]) if !std.setMember(item.link, curated)])
          for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
          if std.length(group.items) > 0
        ];

      local orderGroups(groups, order) =
        local rank = { [order[i]]: i for i in std.range(0, std.length(order) - 1) };
        local keyed = [
          { group: groups[i], key: std.get(rank, groups[i].title, std.length(order) + i) }
          for i in std.range(0, std.length(groups) - 1)
        ];
        [entry.group for entry in std.sort(keyed, function(entry) entry.key)];

      local neighborGroups(obj) =
        local list = std.get(obj, 'list', {});
        local hidden = std.get(list, 'hiddenGroups', []);
        [
          group
          for group in orderGroups(linksGroups(obj) + childGroups(obj) + nodeGroups(obj), std.get(list, 'groupOrder', []))
          if !std.member(hidden, group.title)
        ];

      local safeGet(obj, path) =
        std.foldl(
          function(acc, k)
            if acc != null && std.isObject(acc) && std.objectHasAll(acc, k) then acc[k] else null,
          path,
          obj
        );

      local baseView = {
        local n = self,
        _view:: {
          fragment: error 'view requires a fragment',
          page: c.page {
            fragment:: n._view.fragment,
            breadcrumbs:: c.breadcrumbs { pathTemplate:: std.get($, '_pathTemplate', []), node:: $ },
          },
          html: html.manifestHtml(self.page),
        },
      };

      local listView = baseView {
        _view+:: {
          fragment: c.list {
            items:: neighborItems($),
            groups:: neighborGroups($),
            columns:: std.get(std.get($, 'list', {}), 'columns', 1),
          },
        },
      };

      local yamlView = baseView {
        _view+:: {
          fragment: c.yaml { data:: $.data },
        },
      };

      local columnValue(item, col) =
        if std.objectHasAll(col, 'value') then col.value(item) else safeGet(item, col.path);

      local isAlphanumeric(ch) =
        (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9');

      local labelWords(label) = [
        word
        for word in std.split(std.join('', [if isAlphanumeric(ch) then ch else ' ' for ch in std.stringChars(label)]), ' ')
        if word != ''
      ];

      local lowerCamelCase(label) =
        local parts = labelWords(std.toString(label));
        if std.length(parts) == 0 then ''
        else std.asciiLower(parts[0]) + std.join('', [std.asciiUpper(part[0]) + part[1:] for part in parts[1:]]);

      local columnKey(col) = std.get(col, 'key', lowerCamelCase(col.label));

      local projectItem(item, columns) = {
        [col.key]: value
        for col in columns
        for value in [columnValue(item, col)]
        if value != null
      };

      local tableView = baseView {
        data:: error 'table requires data',
        local table = std.get($, 'table', {}),
        local at = std.get(table, 'at', ['items']),
        local columns = [col { key: columnKey(col) } for col in std.get(table, 'columns', [])],
        local found = safeGet($.data, at),
        local dataItems = if std.isArray(found) then found else [],
        items: [projectItem(item, columns) for item in dataItems],
        local specs = std.get($, '_paramSpecs', []),
        local params = std.get($, '_params', {}),
        local droppedNames = [spec.name for spec in specs if std.member(['filter', 'sort', 'pagination'], std.get(spec, 'role', null))],
        local cleared = $ { _params: { [k]: params[k] for k in std.objectFields(params) if !std.member(droppedNames, k) } },
        _view+:: {
          fragment:
            c.table {
              items:: $.items,
              columns:: columns,
              rowLinks:: linkspecs.rowLinksFor($, std.get($, 'linkSpecs', []), at),
              pagination:: std.get(std.get($, 'links', {}), 'pagination', null),
              params:: c.params {
                paramSpecs:: specs,
                params:: params,
                open:: std.get(std.get(table, 'params', {}), 'open', true),
                clearHref:: if std.objectHasAll(cleared, '_queryPath') then cleared._queryPath else null,
              },
            },
        },
      };

      local treeView = baseView {
        _view+:: {
          fragment:
            local tree = std.get($, 'tree', {});
            c.resource {
              items:: neighborItems($),
              groups:: neighborGroups($),
              columns:: std.get(std.get($, 'list', {}), 'columns', 1),
              content:: c.tree {
                nodes:: std.get(tree, 'nodes', []),
                item:: std.get(tree, 'item', super.item),
              },
            },
        },
      };

      local resourceView = baseView {
        _view+:: {
          fragment: c.resource {
            data:: $.data,
            items:: neighborItems($),
            groups:: neighborGroups($),
            columns:: std.get(std.get($, 'list', {}), 'columns', 1),
            stacked:: std.get(std.get($, 'resource', {}), 'stacked', false),
          },
        },
      };

      local actionView = baseView {
        _view+:: {
          fragment: c.action {
            evaluationId:: std.get($, '_evaluationId', ''),
            evaluatedAt:: std.get($, '_evaluatedAt', ''),
            summary:: std.get($, '_summary', ''),
            paramSpecs:: std.get($, '_paramSpecs', []),
            params:: std.get($, '_params', {}),
            initialValues:: std.get($, '_paramInitialValues', {}),
            action:: std.get($, '_action', null),
          },
        },
      };

      local failureView = failure.withFailure {
        _view+:: {
          fragment: if $._failure != null then c.failure { failure:: $._failure } else super.fragment,
        },
      };

      local withNode = {
        view+: failureView,
        node: self.view + linkspecs.withLinkSpecs,
      };

      {
        default: { view: listView } + withNode,
        list: { view: listView, component: c.list } + withNode,
        table: { view: tableView, component: c.table } + withNode,
        tree: { view: treeView, component: c.tree } + withNode,
        yaml: { view: yamlView, component: c.yaml } + withNode,
        resource: { view: resourceView, component: c.resource } + withNode,
        action: { view: actionView, component: c.action } + withNode,
        failure: { view: failureView, component: c.failure },
        page: { component: c.page },
        breadcrumbs: { component: c.breadcrumbs },
      };

    function(browse)
      a.list.view {
        local n = self,
        datasource:: 'default',
        expr:: error 'Labels requires expr',
        link:: error 'Labels requires link',
        group:: browse.defaultGroup(n),
        response:: browse.result(n.datasource, n.expr, std.get(n, 'from', 'now-5m'), std.get(n, 'to', 'now')),
        data: browse.labelNames(n.response),
        links: { [n.group]: { [name]: n.link(name) for name in n.data } },
      };
  local nodesValuesLib =
    local a =
      local failure =
        local isFailure(value) = std.isObject(value) && std.objectHas(value, '_failure');

        {
          isFailure: isFailure,
          withFailure: {
            _failure:: if isFailure(std.get(self, 'response')) then self.response._failure else null,
          },
        };
      local linkspecs =
        local url(u) = std.native('invoke:url')('format', [u]);

        local walk(current, remaining) =
          if std.length(remaining) == 0 then
            if std.type(current) == 'array' then current else [current]
          else
            local next =
              if std.type(current) == 'object' then std.get(current, remaining[0], null)
              else null;
            if next == null then []
            else if std.type(next) == 'array' then
              std.flatMap(function(item) walk(item, remaining[1:]), next)
            else
              walk(next, remaining[1:]);

        local itemPath(item, path) =
          std.foldl(
            function(acc, seg) if std.type(acc) == 'object' then std.get(acc, seg, null) else null,
            path,
            item
          );

        local keyLabels(keySegs, item) = [
          if std.objectHas(seg, 'const') then seg.const else std.toString(itemPath(item, seg.path))
          for seg in keySegs
        ];

        local nestEntries(entries, depth) =
          local nestGroup(group) =
            local ending = [e for e in group if std.length(e.labels) == depth + 1];
            local deeper = [e for e in group if std.length(e.labels) > depth + 1];
            if std.length(deeper) == 0 then ending[std.length(ending) - 1].value
            else if std.length(ending) == 0 then nestEntries(deeper, depth + 1)
            else ending[std.length(ending) - 1].value + nestEntries(deeper, depth + 1);
          local sorted = std.sort(entries, function(e) e.labels[depth]);
          local n = std.length(sorted);
          local starts = [i for i in std.range(0, n - 1) if i == 0 || sorted[i].labels[depth] != sorted[i - 1].labels[depth]];
          local bounds = starts + [n];
          {
            [sorted[bounds[j]].labels[depth]]: nestGroup(sorted[bounds[j]:bounds[j + 1]])
            for j in std.range(0, std.length(starts) - 1)
          };

        local splitPrefix(valueSegs) =
          if std.length(valueSegs) == 0 then { prefix: [], suffix: [] }
          else if std.objectHas(valueSegs[0], 'param') || std.objectHas(valueSegs[0], 'path') then { prefix: [], suffix: valueSegs }
          else
            local rest = splitPrefix(valueSegs[1:]);
            { prefix: [valueSegs[0]] + rest.prefix, suffix: rest.suffix };

        local originValue(node, name) =
          if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else node[name];

        local resolveBase(root, node, prefixSegs) =
          std.foldl(
            function(acc, seg)
              if std.objectHas(seg, 'const') then acc[seg.const]
              else acc[seg.origin](std.toString(originValue(node, seg.origin))),
            prefixSegs,
            root
          );

        local resolveKey(spec, item) =
          if std.type(spec) == 'string' then spec
          else
            local raw = itemPath(item, spec.path);
            if std.objectHas(spec, 'transform') then spec.transform(raw) else raw;

        local resolveFromBase(base, item, suffixSegs) =
          std.foldl(
            function(acc, seg)
              if std.objectHas(seg, 'param') then
                acc[resolveKey(seg.param, item)](std.toString(itemPath(item, seg.path)))
              else if std.objectHas(seg, 'const') then
                acc[seg.const]
              else
                acc[resolveKey(seg, item)],
            suffixSegs,
            base
          );

        local resolvable(item, valueSegs) =
          std.all(
            [itemPath(item, seg.path) != null for seg in valueSegs if std.objectHas(seg, 'path')] +
            [
              itemPath(item, seg.param.path) != null
              for seg in valueSegs
              if std.objectHas(seg, 'param') && std.type(seg.param) == 'object'
            ]
          );

        local resolveLiteralSegment(node, item, seg) =
          if std.objectHas(seg, 'const') then seg.const
          else if std.objectHas(seg, 'origin') then std.toString(originValue(node, seg.origin))
          else resolveKey(seg, item);

        local resolveLiteralSegments(node, item, segs) =
          std.foldl(function(acc, seg) acc + resolveLiteralSegment(node, item, seg), segs, '');

        local resolveUrl(node, item, literal) =
          local query = std.get(literal, 'query', {});
          url({
            scheme: std.get(literal, 'scheme', null),
            host: resolveLiteralSegments(node, item, std.get(literal, 'host', [])),
            path: [resolveLiteralSegment(node, item, seg) for seg in std.get(literal, 'path', [])],
            params: { [k]: resolveLiteralSegments(node, item, query[k]) for k in std.objectFields(query) },
          });

        local urlSegments(literal) =
          std.get(literal, 'host', []) + std.get(literal, 'path', [])
          + std.flattenArrays([literal.query[k] for k in std.objectFields(std.get(literal, 'query', {}))]);

        local specEntries(node, spec, root) =
          if std.type(spec.value) == 'object' then
            local segs = urlSegments(spec.value);
            [
              if resolvable(item, segs)
              then { labels: keyLabels(spec.keys, item), value: resolveUrl(node, item, spec.value) }
              else null
              for item in walk(node.data, spec.at)
            ]
          else
            local split = splitPrefix(spec.value);
            local base = resolveBase(root, node, split.prefix);
            [
              if resolvable(item, spec.value)
              then { labels: keyLabels(spec.keys, item), value: resolveFromBase(base, item, split.suffix) }
              else null
              for item in walk(node.data, spec.at)
            ];

        local linksFromEntries(entriesPerSpec) =
          local entries = [e for entries in entriesPerSpec for e in entries if e != null];
          if std.length(entries) == 0 then {} else nestEntries(entries, 0);

        local buildLinks(node, specs, root=import 'root') =
          linksFromEntries([specEntries(node, spec, root) for spec in specs]);

        local rowLinksFor(node, specs, at) =
          local matches = [i for i in std.range(0, std.length(specs) - 1) if specs[i].at == at];
          if std.length(matches) == 0 then []
          else
            local entries =
              if std.objectHasAll(node, '_linkEntries') then node._linkEntries[matches[0]]
              else specEntries(node, specs[matches[0]], import 'root');
            [if e == null then null else e.value for e in entries];

        {
          buildLinks: buildLinks,
          rowLinksFor: rowLinksFor,
          withLinkSpecs: {
            linkSpecs:: [],
            _linkEntries:: [specEntries(self, spec, import 'root') for spec in self.linkSpecs],
            links: linksFromEntries(self._linkEntries),
          },
        };
      local c = {
        list:
          local style = |||
            @scope (.list) {
              :scope {
                font-family: monospace;
                display: inline-flex;
                flex-direction: column;
                gap: 0.25em;
              }
              a {
                color: var(--primary-color);
                border-radius: 0.5em;
              }
              a:hover {
                text-decoration: none;
              }
              a:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              ul {
                list-style: none;
                margin: 0;
                padding: 0;
              }
              :scope.columns {
                flex-direction: row;
                flex-wrap: wrap;
                align-items: flex-start;
              }
              .list-column {
                display: flex;
                flex-direction: column;
                gap: 0.25em;
              }
            }
          |||;

          local itemList = {
            local c = self,
            items:: error 'ItemList requires items',
            html: {
              element: 'ul',
              children: [
                {
                  element: 'li',
                  children: [{
                    element: 'a',
                    attributes: { href: item.link } + (
                      if std.get(item, 'external', false)
                      then { target: '_blank', rel: 'noopener noreferrer' }
                      else {}
                    ),
                    children: [item.text],
                  }],
                }
                for item in c.items
              ],
            },
          };

          local card = {
            local c = self,
            title:: null,
            items:: error 'Card requires items',
            lines:: std.length(c.items) + (if c.title == null then 0 else 1),
            html: {
              element: 'nav',
              attributes: { class: 'card' },
              children:
                (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                + [itemList { items:: c.items }],
            },
          };

          local column = {
            local c = self,
            cards:: error 'Column requires cards',
            html: {
              element: 'div',
              attributes: { class: 'list-column' },
              children: [card.html for card in c.cards],
            },
          };

          local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

          local distribute(cards, count) =
            local target = lineCount(cards) / count;
            std.foldl(
              function(columns, card)
                local last = columns[std.length(columns) - 1];
                if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                then columns + [[card]]
                else columns[:std.length(columns) - 1] + [last + [card]],
              cards,
              [[]]
            );

          {
            local c = self,
            items:: error 'List requires items',
            groups:: [],
            columns:: 1,
            style:: '',
            local cards =
              (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
              + [card { title:: group.title, items:: group.items } for group in c.groups],
            html: [
              { element: 'style', children: [style] },
              {
                element: 'aside',
                attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                children:
                  if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                  else [card.html for card in cards],
              },
            ],
          },
        table:
          local style = |||
            @scope (.table-card) {
              :scope.card {
                padding: 0.25em;
              }
              :scope {
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.5em;
              }
            }
            @scope (.table) {
              :scope {
                border-collapse: separate;
                border-spacing: 0;
                font-family: monospace;
              }
              th {
                color: var(--primary-color);
                font-weight: bold;
                padding: 0.3em 0.4em;
                cursor: pointer;
                user-select: none;
                white-space: nowrap;
              }
              th:hover {
                text-decoration: underline;
              }
              th.sort-asc::after {
                content: ' ↑';
              }
              th.sort-desc::after {
                content: ' ↓';
              }
              td {
                padding: 0;
                border-top: 2px solid transparent;
                border-bottom: 2px solid transparent;
              }
              td:first-child {
                border-left: 2px solid transparent;
              }
              td:last-child {
                border-right: 2px solid transparent;
              }
              td > * {
                display: block;
                box-sizing: border-box;
                height: 100%;
                padding: 0.3em 0.4em;
              }
              td > a {
                text-decoration: none;
                color: var(--on-background-color);
              }
              tbody tr:has(a):hover {
                background-color: var(--container-low-color);
              }
              tbody tr:has(a:focus) td {
                background-color: var(--container-low-color);
                border-color: var(--primary-color);
              }
              tbody tr:has(a:focus) td:first-child {
                border-radius: 0.8em 0 0 0.8em;
              }
              tbody tr:has(a:focus) td:last-child {
                border-radius: 0 0.8em 0.8em 0;
              }
              td > a:focus {
                outline: none;
              }
              td.empty {
                text-align: center;
                opacity: 0.6;
              }
            }
            @scope (.table-pagination) {
              :scope {
                display: flex;
                align-items: stretch;
                width: fit-content;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                overflow: hidden;
                background: var(--container-low-color);
                font-family: monospace;
              }
              a, span.disabled {
                display: flex;
                align-items: center;
                justify-content: center;
                line-height: 1;
                width: 2.6rem;
                height: 2.6rem;
                font-size: 1.4em;
                border-right: 1px solid var(--border-color);
                text-decoration: none;
                color: var(--on-background-color);
              }
              a:last-child, span.disabled:last-child {
                border-right: none;
              }
              a:hover {
                background-color: var(--background-color);
              }
              span.disabled {
                opacity: 0.4;
              }
            }
          |||;

          local sortScript = |||
            (function () {
              if (window.__tableSortBound) return;
              window.__tableSortBound = true;

              var observer = null;

              function headers(table) {
                return Array.prototype.slice.call(table.querySelectorAll('thead th'));
              }

              function cellText(row, i) {
                var td = row.children[i];
                return td ? td.textContent.trim() : '';
              }

              function compare(a, b) {
                var na = Number(a);
                var nb = Number(b);
                if (a !== '' && b !== '' && !isNaN(na) && !isNaN(nb)) return na - nb;
                return a.localeCompare(b);
              }

              function apply(table) {
                var ths = headers(table);
                ths.forEach(function (th) { th.classList.remove('sort-asc', 'sort-desc'); });
                var tbody = table.querySelector('tbody');
                if (!tbody || tbody.querySelector('td.empty')) return;
                var rows = Array.prototype.slice.call(tbody.querySelectorAll('tr'));
                rows.forEach(function (r, idx) { if (r.dataset.order === undefined) r.dataset.order = String(idx); });
                var key = window.hashParams.get('sort');
                var desc = window.hashParams.get('dir') === 'desc';
                var i = -1;
                ths.forEach(function (th, idx) { if (th.dataset.col === key) i = idx; });
                if (i >= 0) ths[i].classList.add(desc ? 'sort-desc' : 'sort-asc');
                rows.sort(function (a, b) {
                  if (i < 0) return Number(a.dataset.order) - Number(b.dataset.order);
                  var r = compare(cellText(a, i), cellText(b, i));
                  return desc ? -r : r;
                });
                rows.forEach(function (r) { tbody.appendChild(r); });
              }

              function applyAll() {
                if (observer) observer.disconnect();
                document.querySelectorAll('table.table').forEach(apply);
                if (observer) {
                  var target = document.getElementById('node') || document.body;
                  if (target) observer.observe(target, { childList: true, subtree: true });
                }
              }

              document.addEventListener('click', function (e) {
                var th = e.target.closest ? e.target.closest('th') : null;
                if (!th || !th.dataset.col) return;
                var table = th.closest('table.table');
                if (!table) return;
                var key = th.dataset.col;
                var curKey = window.hashParams.get('sort');
                var curDesc = window.hashParams.get('dir') === 'desc';
                if (curKey !== key) {
                  window.hashParams.set('sort', key);
                  window.hashParams.remove('dir');
                } else if (!curDesc) {
                  window.hashParams.set('dir', 'desc');
                } else {
                  window.hashParams.remove('sort');
                  window.hashParams.remove('dir');
                }
                applyAll();
              });

              function init() {
                observer = new MutationObserver(applyAll);
                applyAll();
              }

              if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
              else init();
            })();
          |||;

          local slug(label) = std.asciiLower(std.strReplace(std.toString(label), ' ', '-'));

          local cellText(item, col) =
            local val = std.get(item, col.key, null);
            if val == null then '' else std.toString(val);

          local rowHref(target) =
            if std.type(target) == 'object' && std.objectHasAll(target, '_queryPath')
            then target._queryPath
            else null;

          local cell = {
            local c = self,
            item:: error 'Cell requires item',
            col:: error 'Cell requires col',
            href:: null,
            first:: true,
            local text = cellText(c.item, c.col),
            html:
              if c.href == null then
                { element: 'span', children: [text] }
              else
                { element: 'a', attributes: { href: c.href } + (if c.first then {} else { tabindex: '-1' }), children: [text] },
          };

          local emptyRow = {
            local c = self,
            columnCount:: error 'EmptyRow requires columnCount',
            html: {
              element: 'tr',
              children: [{
                element: 'td',
                attributes: { class: 'empty', colspan: std.max(1, c.columnCount) },
                children: [{ element: 'span', children: ['No items'] }],
              }],
            },
          };

          local navLink = {
            local c = self,
            icon:: error 'NavLink requires icon',
            title:: error 'NavLink requires title',
            href:: null,
            html:
              if c.href == null then
                { element: 'span', attributes: { class: 'disabled', title: c.title }, children: [c.icon] }
              else
                { element: 'a', attributes: { href: c.href, title: c.title }, children: [c.icon] },
          };

          local paginationDirections = [
            { key: 'first', icon: '«', title: 'First page' },
            { key: 'prev', icon: '‹', title: 'Previous page' },
            { key: 'next', icon: '›', title: 'Next page' },
            { key: 'last', icon: '»', title: 'Last page' },
          ];

          local paginationNav = {
            local c = self,
            pagination:: null,
            local links = if c.pagination == null then {} else c.pagination,
            visible:: std.length(std.objectFields(links)) > 0,
            html: {
              element: 'div',
              attributes: { class: 'table-pagination' },
              children: [
                local target = std.get(links, dir.key, null);
                (navLink {
                   icon:: dir.icon,
                   title:: dir.title,
                   href:: if target == null then null else target._queryPath,
                 }).html
                for dir in paginationDirections
              ],
            },
          };

          {
            local c = self,
            items:: error 'Table requires items',
            columns:: [],
            rowLinks:: [],
            pagination:: null,
            params:: null,
            local rows = if std.isArray(c.items) then c.items else [],
            local nav = paginationNav { pagination:: c.pagination },
            html: [
              { element: 'style', children: [style] },
            ] + (if c.params != null && c.params.visible then [c.params] else []) + [
              {
                element: 'div',
                attributes: { class: 'card table-card' },
                children: [
                  {
                    element: 'table',
                    attributes: { class: 'table' },
                    children: [
                      {
                        element: 'thead',
                        children: [{
                          element: 'tr',
                          children: [
                            { element: 'th', attributes: { 'data-col': slug(col.label) }, children: [col.label] }
                            for col in c.columns
                          ],
                        }],
                      },
                      {
                        element: 'tbody',
                        children:
                          if std.length(rows) == 0 then [emptyRow { columnCount:: std.length(c.columns) }]
                          else [
                            local item = rows[r];
                            local href = rowHref(if r < std.length(c.rowLinks) then c.rowLinks[r] else null);
                            {
                              element: 'tr',
                              children: [
                                { element: 'td', children: [cell { item:: item, col:: c.columns[i], href:: href, first:: i == 0 }] }
                                for i in std.range(0, std.length(c.columns) - 1)
                              ],
                            }
                            for r in std.range(0, std.length(rows) - 1)
                          ],
                      },
                    ],
                  },
                ] + (if nav.visible then [nav.html] else []),
              },
              { element: 'script', children: [{ html: sortScript }] },
            ],
          },
        tree:
          local style = |||
            @scope (.tree) {
              :scope {
                font-family: monospace;
                display: block;
                overflow-x: auto;
                line-height: 1.3;
              }
              ul {
                list-style: none;
                margin: 0;
                padding: 0;
              }
              li {
                white-space: pre;
              }
              a {
                color: var(--primary-color);
              }
              a:hover {
                text-decoration: none;
              }
              .prefix {
                opacity: 0.4;
                user-select: none;
              }
              .detail {
                opacity: 0.55;
                margin-left: 0.75em;
                font-size: 0.85em;
              }
            }
          |||;

          local link = {
            local c = self,
            node:: error 'Link requires a node',
            html: {
              element: 'a',
              attributes: { href: c.node.link },
              children: [c.node.text],
            },
          };

          local rowsOf(nodes, indent, root) = std.flatMap(
            function(i)
              local node = nodes[i];
              local last = i == std.length(nodes) - 1;
              [{
                node: node,
                prefix: if root then '' else indent + (if last then '╰─ ' else '├─ '),
              }] + rowsOf(
                std.get(node, 'children', []),
                if root then '' else indent + (if last then '   ' else '│  '),
                false,
              ),
            std.range(0, std.length(nodes) - 1)
          );

          local row = {
            local c = self,
            prefix:: error 'Row requires a prefix',
            item:: error 'Row requires an item',
            html: {
              element: 'li',
              children: [
                { element: 'span', attributes: { class: 'prefix' }, children: [c.prefix] },
                c.item,
              ],
            },
          };

          local rowList = {
            local c = self,
            rows:: error 'RowList requires rows',
            item:: error 'RowList requires an item',
            html: {
              element: 'ul',
              children: [
                row { prefix:: r.prefix, item:: c.item { node:: r.node } }
                for r in c.rows
              ],
            },
          };

          {
            local c = self,
            nodes:: error 'Tree requires nodes',
            item:: link,
            html: [
              { element: 'style', children: [style] },
              {
                element: 'section',
                attributes: { class: 'tree card' },
                children: [rowList { rows:: rowsOf(c.nodes, '', true), item:: c.item }],
              },
            ],
          },
        yaml:
          local yaml = {
            local c = self,

            indent(depth)::
              std.join('', std.makeArray(depth * 2, function(_) ' ')),

            scalar(v)::
              if std.type(v) == 'null' then 'null'
              else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
              else if std.type(v) == 'object' then '{}'
              else if std.type(v) == 'array' then '[]'
              else '%s' % v,

            at(links, k)::
              if std.isObject(links) && std.isString(k) then std.get(links, k, null)
              else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
              else null,

            href(target)::
              if std.isString(target) then target
              else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
              else null,

            link(target, children, style)::
              local href = c.href(target);
              if href == null then { element: 'span', attributes: { style: style }, children: children }
              else { element: 'a', attributes: { href: href, style: style }, children: children },

            key(k, target)::
              c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

            value(v, target)::
              if c.href(target) == null then c.scalar(v)
              else c.link(target, [c.scalar(v)], 'color: inherit'),

            isMultiline(v)::
              std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

            leaf:: {
              local l = self,
              prefix:: [],
              data:: error 'leaf requires data',
              target:: null,
              depth:: 0,
              html:
                if !c.isMultiline(l.data) then
                  [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                else
                  local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                  local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                  local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                  [{ element: 'div', children: l.prefix + [indicator] }] + [
                    { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                    for line in lines
                  ],
            },

            isLeaf(value)::
              !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

            mapLeaves(value, fn, path=[])::
              if c.isLeaf(value) then fn(path, value)
              else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
              else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

            row(key, value, links, depth, bullet)::
              if !c.isLeaf(value) then
                [{ element: 'div', children: [
                  c.indent(depth),
                  bullet,
                  c.key(key, null),
                  ':',
                ] }] + c.children(value, links, depth + 1)
              else
                (c.leaf {
                   prefix:: [
                     c.indent(depth),
                     bullet,
                     c.key(key, c.at(links, 'key')),
                     ': ',
                   ],
                   data:: value,
                   target:: c.at(links, 'value'),
                   depth:: depth,
                 }).html,

            children(value, links, depth)::
              if std.type(value) == 'object' then
                std.flatMap(
                  function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                  std.objectKeysValues(value)
                )
              else
                std.flatMap(
                  function(i)
                    local item = value[i];
                    local itemLinks = c.at(links, i);
                    if std.type(item) == 'object' then
                      local kvs = std.objectKeysValues(item);
                      c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                      std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                    else
                      (c.leaf {
                         prefix:: [c.indent(depth), '- '],
                         data:: item,
                         target:: c.at(itemLinks, 'value'),
                         depth:: depth,
                       }).html,
                  std.range(0, std.length(value) - 1)
                ),
          };

          local style = |||
            .yaml {
              white-space: pre-wrap;
              word-break: break-all;
            }
            .yaml a {
              text-decoration: none;
            }
            .yaml a:hover {
              text-decoration: underline;
            }
          |||;

          {
            local c = self,
            data:: error 'Yaml requires data',
            embeddedLinks:: null,
            mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
            html: [
              { element: 'style', children: [style] },
              { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
            ],
          },
        page:
          local pageStyle = |||
            * {
              margin: 0;
              padding: 0;
            }
            :root {
              color-scheme: light dark;
              --primary-color: light-dark(#0451a5, #569cd6);
              --error-color: light-dark(#c62828, #f48771);
              --on-background-color: light-dark(
                color-mix(in srgb, var(--primary-color) 12%, black),
                color-mix(in srgb, var(--primary-color) 12%, white)
              );
              --background-color: light-dark(
                color-mix(in srgb, var(--primary-color) 3%, white),
                color-mix(in srgb, var(--primary-color) 8%, black)
              );
              --container-low-color: light-dark(
                color-mix(in srgb, var(--primary-color) 8%, white),
                color-mix(in srgb, var(--primary-color) 15%, black)
              );
              --border-color: light-dark(
                color-mix(in srgb, var(--primary-color) 20%, white),
                color-mix(in srgb, var(--primary-color) 30%, black)
              );
            }
            body {
              background-color: var(--background-color);
              color: var(--on-background-color);
              padding: 0.5em;
            }
            .card {
              display: inline-block;
              border: 1px solid var(--border-color);
              border-radius: 0.5em;
              padding: 0.75em;
            }
            .deck {
              display: contents;
            }
            .deck:has(.breadcrumbs),
            .deck:has(.card ~ .card),
            .deck:has(.list):has(.yaml) {
              display: inline-flex;
              flex-direction: column;
              align-items: flex-start;
              gap: 0.25em;
              border: 1px solid var(--border-color);
              border-radius: 0.5em;
              padding: 0.25em;
            }
          |||;

          local hashScript = |||
            (function () {
              if (window.hashParams) return;

              function read() {
                return new URLSearchParams(window.location.hash.slice(1));
              }

              function serialize(p) {
                var parts = [];
                p.forEach(function (value, key) {
                  parts.push(value === '' ? encodeURIComponent(key) : encodeURIComponent(key) + '=' + encodeURIComponent(value));
                });
                return parts.join('&');
              }

              function write(p) {
                var s = serialize(p);
                var base = window.location.pathname + window.location.search;
                history.replaceState(null, '', s ? base + '#' + s : base);
              }

              window.hashParams = {
                get: function (key) {
                  return read().get(key);
                },
                has: function (key) {
                  return read().has(key);
                },
                set: function (key, value) {
                  var p = read();
                  if (value === null || value === undefined) p.delete(key);
                  else p.set(key, value);
                  write(p);
                },
                remove: function (key) {
                  this.set(key, null);
                },
              };
            })();
          |||;
          local navScript = |||
            (function () {
              if (typeof HTMLElement === 'undefined') return;

              var GROUPS = [
                { key: 'breadcrumbs', title: 'breadcrumbs' },
                { key: 'links', title: 'links' },
                { key: 'table', title: 'table' },
              ];

              function scrapeItems() {
                var items = [];
                document.querySelectorAll('.breadcrumbs a[href]').forEach(function (a) {
                  var text = a.textContent.trim();
                  if (text) items.push({ text: text, link: a.href, group: 'breadcrumbs' });
                });
                document.querySelectorAll('.list a[href]').forEach(function (a) {
                  var text = a.textContent.trim();
                  if (text) items.push({ text: text, link: a.href, group: 'links' });
                });
                document.querySelectorAll('.table tbody tr').forEach(function (tr) {
                  var a = tr.querySelector('a[href]');
                  if (!a) return;
                  var text = Array.prototype.map
                    .call(tr.querySelectorAll('td'), function (td) { return td.textContent.trim(); })
                    .filter(Boolean)
                    .join('  ');
                  if (text) items.push({ text: text, link: a.href, group: 'table' });
                });
                return items;
              }

              function isBoundary(ch) {
                return ch === undefined || /[\s_\/\-.]/.test(ch);
              }

              function fuzzyScore(query, text) {
                if (!query) return 0;
                var q = query.toLowerCase();
                var t = text.toLowerCase();
                var score = 0;
                var qi = 0;
                var prev = -2;
                for (var ti = 0; ti < t.length && qi < q.length; ti++) {
                  if (t[ti] === q[qi]) {
                    score += ti === prev + 1 ? 3 : 1;
                    if (isBoundary(t[ti - 1])) score += 2;
                    prev = ti;
                    qi++;
                  }
                }
                return qi === q.length ? score : -1;
              }

              function rank(query, items) {
                if (!query) return items.slice();
                var scored = [];
                for (var i = 0; i < items.length; i++) {
                  var s = fuzzyScore(query, items[i].text);
                  if (s >= 0) scored.push({ item: items[i], score: s, index: i });
                }
                scored.sort(function (a, b) { return b.score - a.score || a.index - b.index; });
                return scored.map(function (e) { return e.item; });
              }

              var template = `
                <style>
                  :host { font-family: monospace; }
                  dialog {
                    border: 1px solid var(--border-color);
                    border-radius: 0.5em;
                    background: var(--background-color);
                    color: var(--on-background-color);
                    padding: 0;
                    width: min(90vw, 42em);
                    margin-top: 12vh;
                    box-shadow: 0 0.5em 2em rgba(0, 0, 0, 0.35);
                  }
                  dialog::backdrop { background: rgba(0, 0, 0, 0.4); }
                  input {
                    width: 100%;
                    box-sizing: border-box;
                    font: inherit;
                    padding: 0.6em 0.75em;
                    border: none;
                    border-bottom: 1px solid var(--border-color);
                    background: transparent;
                    color: inherit;
                    outline: none;
                  }
                  ul { list-style: none; margin: 0; padding: 0.25em; max-height: 50vh; overflow-y: auto; }
                  li {
                    padding: 0.35em 0.5em;
                    border-radius: 0.25em;
                    cursor: pointer;
                    white-space: nowrap;
                    overflow: hidden;
                    text-overflow: ellipsis;
                  }
                  li.selected { background: var(--container-low-color); }
                  li.empty { opacity: 0.6; cursor: default; }
                  li.group {
                    cursor: default;
                    padding: 0.5em 0.5em 0.15em;
                    opacity: 0.5;
                    font-size: 0.85em;
                    text-transform: uppercase;
                    letter-spacing: 0.05em;
                  }
                  li.group:first-child { padding-top: 0.15em; }
                </style>
                <dialog part="modal">
                  <input type="text" autocomplete="off" spellcheck="false" placeholder="Jump to…" />
                  <ul></ul>
                </dialog>
              `;

              class QuickNav extends HTMLElement {
                connectedCallback() {
                  if (!this.shadowRoot) this.attachShadow({ mode: 'open' });
                  this.shadowRoot.innerHTML = template;
                  this.modal = this.shadowRoot.querySelector('dialog');
                  this.input = this.shadowRoot.querySelector('input');
                  this.results = this.shadowRoot.querySelector('ul');
                  this.items = [];
                  this.matches = [];
                  this.itemEls = [];
                  this.selected = 0;

                  this.input.addEventListener('input', function () {
                    this.selected = 0;
                    this.render();
                  }.bind(this));

                  this.modal.addEventListener('keydown', this.onKeydown.bind(this));
                  this.modal.addEventListener('click', function (e) {
                    if (e.target === this.modal) this.closeModal();
                  }.bind(this));
                  this.modal.addEventListener('close', function () {
                    window.hashParams.remove('quick-nav');
                  });

                  if (!window.__quickNavBound) {
                    window.__quickNavBound = true;
                    document.addEventListener('keydown', function (e) {
                      if (e.key !== '/' || e.metaKey || e.ctrlKey || e.altKey) return;
                      var el = document.activeElement;
                      while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
                      var tag = el && el.tagName;
                      if (tag === 'INPUT' || tag === 'TEXTAREA' || (el && el.isContentEditable)) return;
                      var nav = document.querySelector('quick-nav');
                      if (nav && !nav.isOpen()) {
                        e.preventDefault();
                        nav.openModal();
                      }
                    }, true);
                  }

                  if (window.hashParams.has('quick-nav')) {
                    requestAnimationFrame(function () { this.openModal(); }.bind(this));
                  }
                }

                isOpen() {
                  return !!(this.modal && this.modal.open);
                }

                openModal() {
                  this.items = scrapeItems();
                  this.input.value = '';
                  this.selected = 0;
                  this.render();
                  this.modal.showModal();
                  this.input.focus();
                  window.hashParams.set('quick-nav', '');
                }

                closeModal() {
                  if (this.modal.open) this.modal.close();
                }

                onKeydown(e) {
                  if (e.key === 'ArrowDown') {
                    e.preventDefault();
                    this.move(1);
                  } else if (e.key === 'ArrowUp') {
                    e.preventDefault();
                    this.move(-1);
                  } else if (e.key === 'Enter') {
                    e.preventDefault();
                    this.choose(e.shiftKey);
                  }
                }

                move(delta) {
                  if (this.matches.length === 0) return;
                  this.selected = (this.selected + delta + this.matches.length) % this.matches.length;
                  this.highlight();
                }

                choose(keepOpen) {
                  var match = this.matches[this.selected];
                  if (!match) return;
                  window.hashParams.remove('quick-nav');
                  var url = new URL(match.link, window.location.href);
                  url.hash = keepOpen ? 'quick-nav' : '';
                  window.location.href = url.toString();
                }

                highlight() {
                  for (var i = 0; i < this.itemEls.length; i++) {
                    var on = i === this.selected;
                    this.itemEls[i].classList.toggle('selected', on);
                    if (on) this.itemEls[i].scrollIntoView({ block: 'nearest' });
                  }
                }

                render() {
                  var self = this;
                  var ranked = rank(this.input.value.trim(), this.items);
                  this.results.innerHTML = '';
                  this.matches = [];
                  this.itemEls = [];

                  GROUPS.forEach(function (group) {
                    var groupItems = ranked.filter(function (m) { return m.group === group.key; });
                    if (groupItems.length === 0) return;
                    var header = document.createElement('li');
                    header.className = 'group';
                    header.textContent = group.title;
                    self.results.appendChild(header);
                    groupItems.forEach(function (match) {
                      var index = self.matches.length;
                      self.matches.push(match);
                      var li = document.createElement('li');
                      li.textContent = match.text;
                      if (index === self.selected) li.classList.add('selected');
                      li.addEventListener('mousemove', function () {
                        self.selected = index;
                        self.highlight();
                      });
                      li.addEventListener('click', function () {
                        self.selected = index;
                        self.choose();
                      });
                      self.results.appendChild(li);
                      self.itemEls.push(li);
                    });
                  });

                  if (this.matches.length === 0) {
                    var empty = document.createElement('li');
                    empty.className = 'empty';
                    empty.textContent = 'No matches';
                    this.results.appendChild(empty);
                  }
                }
              }

              if (!customElements.get('quick-nav')) customElements.define('quick-nav', QuickNav);
            })();
          |||;

          {
            local c = self,
            fragment:: error 'HtmlPage requires a fragment',
            breadcrumbs:: { html: [] },
            html: [
              { doctype: 'html' },
              {
                element: 'html',
                children: [
                  {
                    element: 'head',
                    children: [
                      { element: 'style', children: [pageStyle] },
                      { element: 'script', children: [{ html: hashScript }] },
                    ],
                  },
                  {
                    element: 'body',
                    children: [
                      { element: 'div', attributes: { class: 'deck' }, children: [c.breadcrumbs, c.fragment] },
                      { element: 'quick-nav' },
                      { element: 'script', children: [{ html: navScript }] },
                    ],
                  },
                ],
              },
            ],
          },
        resource:
          local list =
            local style = |||
              @scope (.list) {
                :scope {
                  font-family: monospace;
                  display: inline-flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
                a {
                  color: var(--primary-color);
                  border-radius: 0.5em;
                }
                a:hover {
                  text-decoration: none;
                }
                a:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                ul {
                  list-style: none;
                  margin: 0;
                  padding: 0;
                }
                :scope.columns {
                  flex-direction: row;
                  flex-wrap: wrap;
                  align-items: flex-start;
                }
                .list-column {
                  display: flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
              }
            |||;

            local itemList = {
              local c = self,
              items:: error 'ItemList requires items',
              html: {
                element: 'ul',
                children: [
                  {
                    element: 'li',
                    children: [{
                      element: 'a',
                      attributes: { href: item.link } + (
                        if std.get(item, 'external', false)
                        then { target: '_blank', rel: 'noopener noreferrer' }
                        else {}
                      ),
                      children: [item.text],
                    }],
                  }
                  for item in c.items
                ],
              },
            };

            local card = {
              local c = self,
              title:: null,
              items:: error 'Card requires items',
              lines:: std.length(c.items) + (if c.title == null then 0 else 1),
              html: {
                element: 'nav',
                attributes: { class: 'card' },
                children:
                  (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                  + [itemList { items:: c.items }],
              },
            };

            local column = {
              local c = self,
              cards:: error 'Column requires cards',
              html: {
                element: 'div',
                attributes: { class: 'list-column' },
                children: [card.html for card in c.cards],
              },
            };

            local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

            local distribute(cards, count) =
              local target = lineCount(cards) / count;
              std.foldl(
                function(columns, card)
                  local last = columns[std.length(columns) - 1];
                  if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                  then columns + [[card]]
                  else columns[:std.length(columns) - 1] + [last + [card]],
                cards,
                [[]]
              );

            {
              local c = self,
              items:: error 'List requires items',
              groups:: [],
              columns:: 1,
              style:: '',
              local cards =
                (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
                + [card { title:: group.title, items:: group.items } for group in c.groups],
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'aside',
                  attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                  children:
                    if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                    else [card.html for card in cards],
                },
              ],
            };
          local yaml =
            local yaml = {
              local c = self,

              indent(depth)::
                std.join('', std.makeArray(depth * 2, function(_) ' ')),

              scalar(v)::
                if std.type(v) == 'null' then 'null'
                else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
                else if std.type(v) == 'object' then '{}'
                else if std.type(v) == 'array' then '[]'
                else '%s' % v,

              at(links, k)::
                if std.isObject(links) && std.isString(k) then std.get(links, k, null)
                else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
                else null,

              href(target)::
                if std.isString(target) then target
                else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
                else null,

              link(target, children, style)::
                local href = c.href(target);
                if href == null then { element: 'span', attributes: { style: style }, children: children }
                else { element: 'a', attributes: { href: href, style: style }, children: children },

              key(k, target)::
                c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

              value(v, target)::
                if c.href(target) == null then c.scalar(v)
                else c.link(target, [c.scalar(v)], 'color: inherit'),

              isMultiline(v)::
                std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

              leaf:: {
                local l = self,
                prefix:: [],
                data:: error 'leaf requires data',
                target:: null,
                depth:: 0,
                html:
                  if !c.isMultiline(l.data) then
                    [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                  else
                    local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                    local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                    local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                    [{ element: 'div', children: l.prefix + [indicator] }] + [
                      { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                      for line in lines
                    ],
              },

              isLeaf(value)::
                !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

              mapLeaves(value, fn, path=[])::
                if c.isLeaf(value) then fn(path, value)
                else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
                else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

              row(key, value, links, depth, bullet)::
                if !c.isLeaf(value) then
                  [{ element: 'div', children: [
                    c.indent(depth),
                    bullet,
                    c.key(key, null),
                    ':',
                  ] }] + c.children(value, links, depth + 1)
                else
                  (c.leaf {
                     prefix:: [
                       c.indent(depth),
                       bullet,
                       c.key(key, c.at(links, 'key')),
                       ': ',
                     ],
                     data:: value,
                     target:: c.at(links, 'value'),
                     depth:: depth,
                   }).html,

              children(value, links, depth)::
                if std.type(value) == 'object' then
                  std.flatMap(
                    function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                    std.objectKeysValues(value)
                  )
                else
                  std.flatMap(
                    function(i)
                      local item = value[i];
                      local itemLinks = c.at(links, i);
                      if std.type(item) == 'object' then
                        local kvs = std.objectKeysValues(item);
                        c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                        std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                      else
                        (c.leaf {
                           prefix:: [c.indent(depth), '- '],
                           data:: item,
                           target:: c.at(itemLinks, 'value'),
                           depth:: depth,
                         }).html,
                    std.range(0, std.length(value) - 1)
                  ),
            };

            local style = |||
              .yaml {
                white-space: pre-wrap;
                word-break: break-all;
              }
              .yaml a {
                text-decoration: none;
              }
              .yaml a:hover {
                text-decoration: underline;
              }
            |||;

            {
              local c = self,
              data:: error 'Yaml requires data',
              embeddedLinks:: null,
              mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
              html: [
                { element: 'style', children: [style] },
                { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
              ],
            };

          local style = |||
            .resource {
              display: flex;
              flex-wrap: wrap;
              align-items: flex-start;
              gap: 0.25em;
            }
            .resource > .yaml,
            .resource > .tree {
              flex: 1 1 0;
              min-width: 0;
            }
            .resource.stacked {
              flex-direction: column;
              flex-wrap: nowrap;
            }
            .resource.stacked > .yaml,
            .resource.stacked > .tree {
              flex: none;
            }
          |||;

          {
            local c = self,
            data:: error 'Resource requires data',
            content:: yaml { data:: c.data },
            items:: [],
            groups:: [],
            columns:: 1,
            stacked:: false,
            local links =
              if std.length(c.items) > 0 || std.length(c.groups) > 0 then
                [list { items:: c.items, groups:: c.groups, columns:: c.columns, style:: ' min-width: 8em;' }]
              else [],
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: if c.stacked then 'resource stacked' else 'resource' },
                children: if c.stacked then [c.content] + links else links + [c.content],
              },
            ],
          },
        failure:
          local style = |||
            @scope (.failure-card) {
              :scope.card {
                display: inline-flex;
                flex-direction: column;
                gap: 0.5em;
                padding: 0.75em 1em;
                border-color: var(--error-color);
                font-family: monospace;
              }
              .failure-title {
                margin: 0;
                color: var(--error-color);
                font-weight: bold;
              }
              .failure-message {
                margin: 0;
                white-space: pre-wrap;
                overflow-wrap: anywhere;
              }
            }
          |||;

          {
            local c = self,
            failure:: error 'Failure requires failure',
            local code = std.get(c.failure, 'code', null),
            local reason = std.get(c.failure, 'reason', null),
            local message = std.get(c.failure, 'message', null),
            local title = std.join(' ', [std.toString(part) for part in [code, reason] if part != null && part != '']),
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: 'card failure-card', role: 'alert' },
                children: [
                  { element: 'p', attributes: { class: 'failure-title' }, children: [if title == '' then 'Failure' else title] },
                ] + (
                  if message == null || message == '' then []
                  else [{ element: 'p', attributes: { class: 'failure-message' }, children: [std.toString(message)] }]
                ),
              },
            ],
          },
        breadcrumbs:
          local isVar(seg) = std.length(seg) > 0 && seg[0] == '$';
          local varName(seg) = std.substr(seg, 1, std.length(seg) - 1);
          local varValue(node, name) =
            if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else std.get(node, name, '');

          local style = |||
            @scope (.breadcrumbs) {
              :scope {
                font-family: monospace;
                display: flex;
                flex-wrap: wrap;
                align-items: center;
                gap: 0.4em;
                width: fit-content;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.5em 0.75em;
              }
              a {
                color: var(--primary-color);
                text-decoration: none;
                border-radius: 0.5em;
              }
              a:hover {
                text-decoration: underline;
              }
              a:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .key {
                opacity: 0.55;
              }
              .sep {
                opacity: 0.4;
              }
              .current {
                color: var(--on-background-color);
              }
            }
          |||;

          local crumbInner = {
            local c = self,
            name:: null,
            value:: error 'crumbInner requires value',
            html:
              if c.name == null then [c.value]
              else [{ element: 'span', attributes: { class: 'key' }, children: [c.name + '/'] }, c.value],
          };

          {
            local c = self,
            pathTemplate:: [],
            node:: {},
            local crumbs =
              std.foldl(
                function(acc, seg)
                  local entry =
                    if isVar(seg) then
                      local v = varName(seg);
                      local val = std.toString(varValue(c.node, v));
                      { url: acc.url + '/' + v + '/' + val, name: v, value: val }
                    else
                      { url: acc.url + '/' + seg, name: null, value: seg };
                  {
                    url: entry.url,
                    crumbs: acc.crumbs + [{ name: entry.name, value: entry.value, queryPath: entry.url }],
                  },
                c.pathTemplate,
                { url: '/root', crumbs: [{ name: null, value: 'root', queryPath: '/root' }] }
              ).crumbs,
            html:
              if std.length(c.pathTemplate) == 0 then []
              else [
                { element: 'style', children: [style] },
                {
                  element: 'nav',
                  attributes: { class: 'breadcrumbs' },
                  children: std.flattenArrays([
                    (if i > 0 then [{ element: 'span', attributes: { class: 'sep' }, children: ['›'] }] else []) +
                    [
                      if i == std.length(crumbs) - 1
                      then { element: 'span', attributes: { class: 'current' }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] }
                      else { element: 'a', attributes: { href: crumbs[i].queryPath }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] },
                    ]
                    for i in std.range(0, std.length(crumbs) - 1)
                  ]),
                },
              ],
          },
        action:
          local controlsLib =
            local text(value) = if value == null then null else std.toString(value);

            local option = {
              local c = self,
              value:: error 'option requires a value',
              selected:: false,
              html: {
                element: 'option',
                attributes: { value: c.value, selected: c.selected },
                children: [c.value],
              },
            };

            local numberControl = {
              local c = self,
              name:: error 'numberControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
              },
            };

            local textControl = {
              local c = self,
              name:: error 'textControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'text', name: c.name, value: c.value },
              },
            };

            local selectControl = {
              local c = self,
              name:: error 'selectControl requires a name',
              options:: error 'selectControl requires options',
              value:: null,
              local current = if c.value == null then '' else std.toString(c.value),
              html: {
                element: 'select',
                attributes: { name: c.name },
                children: [
                  option { value:: v, selected:: v == current }
                  for v in [''] + c.options
                ],
              },
            };

            local multiSelectControl = {
              local c = self,
              name:: error 'multiSelectControl requires a name',
              options:: error 'multiSelectControl requires options',
              value:: null,
              local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
              html: {
                element: 'select',
                attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                children: [
                  option { value:: v, selected:: std.member(current, v) }
                  for v in c.options
                ],
              },
            };

            local repeatedTextControl = {
              local c = self,
              name:: error 'repeatedTextControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
              ],
            };

            local hiddenControl = {
              local c = self,
              name:: error 'hiddenControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
              ],
            };

            local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

            local itemSpec(spec) =
              local items = std.get(spec, 'items', 'string');
              if std.isObject(items) then items else { type: items };

            local scalarTypes = ['number', 'string', 'boolean'];

            local scalarControl = {
              local c = self,
              spec:: error 'scalarControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(c.spec),
              html:
                if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                else (textControl { name:: c.name, value:: c.value }).html,
            };

            local arrayControl = {
              local c = self,
              spec:: error 'arrayControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(itemSpec(c.spec)),
              html:
                if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                else (repeatedTextControl { name:: c.name, value:: c.value }).html,
            };

            {
              scalarTypes: scalarTypes,
              scalarControl: scalarControl,
              arrayControl: arrayControl,
              hiddenControl: hiddenControl,
            };
          local script = |||
            function isDirty(controls) {
              return Array.prototype.some.call(controls, function (control) {
                if (control.options) {
                  const defaultIndex = Array.prototype.findIndex.call(control.options, function (option) {
                    return option.defaultSelected;
                  });
                  return control.selectedIndex !== Math.max(defaultIndex, 0);
                }
                return control.value !== control.defaultValue;
              });
            }

            if (typeof HTMLElement !== 'undefined') {
              class ActionCard extends HTMLElement {
                connectedCallback() {
                  this.update = this.update.bind(this);
                  this.addEventListener('input', this.update);
                  this.addEventListener('change', this.update);
                  window.addEventListener('pageshow', this.update);
                  this.update();
                }

                disconnectedCallback() {
                  window.removeEventListener('pageshow', this.update);
                }

                update() {
                  const apply = this.querySelector('form.apply button');
                  if (!apply) return;
                  apply.disabled = isDirty(this.querySelectorAll('form.params input, form.params select'));
                }
              }

              if (!customElements.get('action-card')) customElements.define('action-card', ActionCard);
            }

            if (typeof module !== 'undefined' && module.exports) {
              module.exports = { isDirty };
            }
          |||;

          local style = |||
            @scope (.action) {
              :scope {
                font-family: monospace;
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.75em;
                padding: 0.5em;
              }
              p {
                margin: 0;
              }
              form {
                margin: 0;
              }
              form.params {
                display: flex;
                flex-direction: column;
                gap: 0.5em;
              }
              label {
                display: flex;
                align-items: baseline;
                gap: 0.75em;
              }
              input, select {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 0.6em;
              }
              input:focus, select:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .issue {
                color: var(--error-color);
              }
              .issue.hint {
                color: inherit;
                opacity: 0.6;
              }
              .planned {
                opacity: 0.6;
              }
              .buttons {
                display: flex;
                gap: 0.5em;
                align-self: flex-end;
              }
              button {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.4em 1em;
                cursor: pointer;
              }
              button:hover {
                color: var(--primary-color);
                border-color: var(--primary-color);
              }
              button:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              button:disabled {
                opacity: 0.4;
                cursor: not-allowed;
              }
              button:disabled:hover {
                color: var(--on-background-color);
                border-color: var(--border-color);
              }
            }
          |||;

          local paramsFormId = 'action-params';

          local planned = {
            local c = self,
            at:: error 'planned requires at',
            html: {
              element: 'p',
              attributes: { class: 'planned' },
              children: [
                'Planned ',
                { element: 'time', attributes: { datetime: c.at }, children: [std.strReplace(std.substr(c.at, 0, 19), 'T', ' ')] },
              ],
            },
          };

          local issue = {
            local c = self,
            message:: error 'issue requires a message',
            hint:: false,
            html: {
              element: 'p',
              attributes: { class: if c.hint then 'issue hint' else 'issue' },
              children: [c.message],
            },
          };

          local field = {
            local c = self,
            spec:: error 'field requires a spec',
            params:: {},
            initialValues:: {},
            issues:: [],
            local name = c.spec.name,
            local present = std.objectHas(c.params, name),
            local initial = std.objectHas(c.initialValues, name),
            local value = if present then c.params[name] else if initial then c.initialValues[name] else null,
            html:
              if std.member(controlsLib.scalarTypes, c.spec.type) then [{
                element: 'label',
                children: [
                  { element: 'span', children: [name] },
                  controlsLib.scalarControl { spec:: c.spec, value:: value },
                ],
              }] + [
                issue { message:: i.message, hint:: !present }
                for i in c.issues
                if present || !initial
              ]
              else controlsLib.hiddenControl { name:: name, value:: value },
          };

          local paramsForm = {
            local c = self,
            paramSpecs:: [],
            params:: {},
            initialValues:: {},
            issues:: [],
            html: {
              element: 'form',
              attributes: { id: paramsFormId, class: 'params', method: 'get', autocomplete: 'off' },
              children: [
                field {
                  spec:: spec,
                  params:: c.params,
                  initialValues:: c.initialValues,
                  issues:: [i for i in c.issues if std.get(i, 'param', null) == spec.name],
                }
                for spec in c.paramSpecs
              ],
            },
          };

          local planButton = {
            html: {
              element: 'button',
              attributes: { type: 'submit', form: paramsFormId },
              children: ['Plan'],
            },
          };

          local applyForm = {
            local c = self,
            evaluationId:: error 'applyForm requires an evaluationId',
            label:: 'Apply',
            html: {
              element: 'form',
              attributes: { class: 'apply', method: 'post', action: '/exec' },
              children: [
                { element: 'input', attributes: { type: 'hidden', name: 'evaluationId', value: c.evaluationId } },
                { element: 'button', attributes: { type: 'submit' }, children: [c.label] },
              ],
            },
          };

          {
            local c = self,
            evaluationId:: error 'Action requires an evaluationId',
            evaluatedAt:: '',
            summary:: '',
            label:: 'Apply',
            paramSpecs:: [],
            params:: {},
            initialValues:: {},
            action:: null,
            local hasParams = std.length(c.paramSpecs) > 0,
            local issues = if c.action != null && std.objectHas(c.action, 'issues') then c.action.issues else [],
            local applicable = c.action != null && !std.objectHas(c.action, 'issues'),
            local paramNames = [spec.name for spec in c.paramSpecs if std.member(controlsLib.scalarTypes, spec.type)],
            local formIssues = [i for i in issues if !std.member(paramNames, std.get(i, 'param', null))],
            html: [
              { element: 'style', children: [style] },
            ] + (if hasParams then [{ element: 'script', children: [{ html: script }] }] else []) + [
              {
                element: 'action-card',
                attributes: { class: 'action card' },
                children:
                  (if c.summary != '' then [{ element: 'p', children: [c.summary] }] else []) +
                  (if c.evaluatedAt != '' then [planned { at:: c.evaluatedAt }] else []) +
                  [
                    issue { message:: if std.objectHas(i, 'param') then '%s: %s' % [i.param, i.message] else i.message }
                    for i in formIssues
                  ] +
                  (if hasParams then [paramsForm { paramSpecs:: c.paramSpecs, params:: c.params, initialValues:: c.initialValues, issues:: issues }] else []) +
                  [{
                    element: 'div',
                    attributes: { class: 'buttons' },
                    children:
                      (if hasParams then [planButton] else []) +
                      (if applicable then [applyForm { evaluationId:: c.evaluationId, label:: c.label }] else []),
                  }],
              },
            ],
          },
        params:
          local controlsLib =
            local text(value) = if value == null then null else std.toString(value);

            local option = {
              local c = self,
              value:: error 'option requires a value',
              selected:: false,
              html: {
                element: 'option',
                attributes: { value: c.value, selected: c.selected },
                children: [c.value],
              },
            };

            local numberControl = {
              local c = self,
              name:: error 'numberControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
              },
            };

            local textControl = {
              local c = self,
              name:: error 'textControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'text', name: c.name, value: c.value },
              },
            };

            local selectControl = {
              local c = self,
              name:: error 'selectControl requires a name',
              options:: error 'selectControl requires options',
              value:: null,
              local current = if c.value == null then '' else std.toString(c.value),
              html: {
                element: 'select',
                attributes: { name: c.name },
                children: [
                  option { value:: v, selected:: v == current }
                  for v in [''] + c.options
                ],
              },
            };

            local multiSelectControl = {
              local c = self,
              name:: error 'multiSelectControl requires a name',
              options:: error 'multiSelectControl requires options',
              value:: null,
              local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
              html: {
                element: 'select',
                attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                children: [
                  option { value:: v, selected:: std.member(current, v) }
                  for v in c.options
                ],
              },
            };

            local repeatedTextControl = {
              local c = self,
              name:: error 'repeatedTextControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
              ],
            };

            local hiddenControl = {
              local c = self,
              name:: error 'hiddenControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
              ],
            };

            local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

            local itemSpec(spec) =
              local items = std.get(spec, 'items', 'string');
              if std.isObject(items) then items else { type: items };

            local scalarTypes = ['number', 'string', 'boolean'];

            local scalarControl = {
              local c = self,
              spec:: error 'scalarControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(c.spec),
              html:
                if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                else (textControl { name:: c.name, value:: c.value }).html,
            };

            local arrayControl = {
              local c = self,
              spec:: error 'arrayControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(itemSpec(c.spec)),
              html:
                if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                else (repeatedTextControl { name:: c.name, value:: c.value }).html,
            };

            {
              scalarTypes: scalarTypes,
              scalarControl: scalarControl,
              arrayControl: arrayControl,
              hiddenControl: hiddenControl,
            };

          local style = |||
            @scope (.table-params) {
              :scope.card {
                padding: 0.25em;
              }
              :scope {
                font-family: monospace;
              }
              summary {
                cursor: pointer;
                color: var(--primary-color);
                padding: 0.3em 0.4em;
                user-select: none;
              }
              form {
                display: flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.75em;
                margin: 0;
                padding: 0.3em 0.4em 0.6em;
              }
              .group {
                display: flex;
                flex-direction: column;
                gap: 0.3em;
              }
              .group-title {
                opacity: 0.6;
              }
              .fields {
                display: flex;
                flex-wrap: wrap;
                align-items: flex-end;
                gap: 0.5em 1em;
              }
              label {
                display: flex;
                flex-direction: column;
                gap: 0.2em;
              }
              .values {
                display: flex;
                flex-direction: column;
                gap: 0.2em;
              }
              input, select {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 0.6em;
              }
              input:focus, select:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .buttons {
                display: flex;
                align-items: center;
                gap: 0.75em;
              }
              button {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 1em;
                cursor: pointer;
              }
              button:hover, button:focus {
                color: var(--primary-color);
                border-color: var(--primary-color);
              }
              a {
                color: var(--primary-color);
              }
            }
          |||;

          local isSet(value) = value != null && value != '' && value != [];

          local roleOf(spec) = std.get(spec, 'role', null);

          local field = {
            local c = self,
            spec:: error 'field requires a spec',
            value:: null,
            html: {
              element: 'label',
              children: [
                { element: 'span', children: [c.spec.name] },
                if c.spec.type == 'array' then {
                  element: 'div',
                  attributes: { class: 'values' },
                  children: [controlsLib.arrayControl { spec:: c.spec, value:: c.value }],
                }
                else controlsLib.scalarControl { spec:: c.spec, value:: c.value },
              ],
            },
          };

          local group = {
            local c = self,
            title:: error 'group requires a title',
            specs:: error 'group requires specs',
            params:: {},
            html: {
              element: 'div',
              attributes: { class: 'group' },
              children: [
                { element: 'span', attributes: { class: 'group-title' }, children: [c.title] },
                {
                  element: 'div',
                  attributes: { class: 'fields' },
                  children: [field { spec:: spec, value:: std.get(c.params, spec.name, null) } for spec in c.specs],
                },
              ],
            },
          };

          local clearLink = {
            local c = self,
            href:: error 'clearLink requires an href',
            html: { element: 'a', attributes: { href: c.href }, children: ['Clear'] },
          };

          {
            local c = self,
            paramSpecs:: [],
            params:: {},
            clearHref:: null,
            open:: true,
            local filterSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'filter'],
            local sortSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'sort'],
            local keptSpecs = [spec for spec in c.paramSpecs if !std.member(['filter', 'sort', 'pagination'], roleOf(spec))],
            local active = std.length([spec for spec in filterSpecs + sortSpecs if isSet(std.get(c.params, spec.name, null))]),
            local hasFilters = std.length(filterSpecs) > 0,
            local hasSort = std.length(sortSpecs) > 0,
            local title = if hasFilters && hasSort then 'Filter & sort' else if hasFilters then 'Filter' else 'Sort',
            visible:: hasFilters || hasSort,
            html: [
              { element: 'style', children: [style] },
              {
                element: 'details',
                attributes: { class: 'card table-params', open: c.open || active > 0 },
                children: [
                  { element: 'summary', children: [title + (if active > 0 then ' (%d)' % active else '')] },
                  {
                    element: 'form',
                    attributes: { method: 'get' },
                    children:
                      (if hasFilters then [group { title:: 'Filter', specs:: filterSpecs, params:: c.params }] else []) +
                      (if hasSort then [group { title:: 'Sort', specs:: sortSpecs, params:: c.params }] else []) +
                      [controlsLib.hiddenControl { name:: spec.name, value:: std.get(c.params, spec.name, null) } for spec in keptSpecs] +
                      [{
                        element: 'div',
                        attributes: { class: 'buttons' },
                        children:
                          [{ element: 'button', attributes: { type: 'submit' }, children: ['Apply'] }] +
                          (if active > 0 && c.clearHref != null then [clearLink { href:: c.clearHref }] else []),
                      }],
                  },
                ],
              },
            ],
          },
      };
      local html = {
        manifestHtml(tree): std.native('invoke:html')('manifestHtml', [tree]),
      };

      local isNode(value) =
        std.type(value) == 'object' && std.objectHas(value, '_node') && std.objectHasAll(value, '_queryPath');

      local collectNeighbors(obj, textPrefix='', exclude=[], linkStrings=false, parent=[]) =
        std.flatMap(
          function(k)
            if std.member(exclude, k) || std.substr(k, 0, 1) == '_' then []
            else
              local value = obj[k];
              local textPath = if textPrefix == '' then k else '%s/%s' % [textPrefix, k];
              if isNode(value) then [{ link: value._queryPath, text: textPath, name:: k, parent:: parent }]
              else if std.type(value) == 'object' then collectNeighbors(value, textPath, exclude, linkStrings, parent + [k])
              else if linkStrings && std.type(value) == 'string' then [{ link: value, text: textPath, external: true, name:: k, parent:: parent }]
              else [],
          std.objectFields(obj)
        );

      local linksItems(obj) =
        local links = std.get(obj, 'links', {});
        if std.type(links) != 'object' then []
        else std.flatMap(
          function(k)
            local value = links[k];
            if isNode(value) then [{ link: value._queryPath, text: k }]
            else if std.type(value) == 'string' then [{ link: value, text: k, external: true }]
            else [],
          std.objectFields(links)
        );

      local filterItems(obj, title, items) =
        local hidden = std.get(std.get(std.get(obj, 'list', {}), 'hiddenItems', {}), title, []);
        [item for item in items if !std.member(hidden, item.text)];

      local groupByParent(prefix, items) =
        if std.all([std.length(item.parent) == 0 for item in items]) then [{ title: prefix, items: items }]
        else
          local titleOf(item) = std.join('/', [prefix] + item.parent);
          [
            { title: title, items: [item { text: item.name } for item in items if titleOf(item) == title] }
            for title in std.set([titleOf(item) for item in items])
          ];

      local linksGroups(obj) =
        local links = std.get(obj, 'links', {});
        if std.type(links) != 'object' then []
        else std.flatMap(
          function(k)
            local value = links[k];
            if std.type(value) == 'object' && !isNode(value) then [
              group
              for parent in groupByParent(k, collectNeighbors(value, linkStrings=true))
              for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
            ]
            else [],
          std.objectFields(links)
        );

      local curatedLinks(obj) =
        std.set([
          item.link
          for item in linksItems(obj) + std.flatMap(function(group) group.items, linksGroups(obj))
        ]);

      local neighborKeys(obj) = [
        k
        for k in std.objectFields(obj)
        if !std.member(['data', '_view', 'links'], k) && std.substr(k, 0, 1) != '_' && std.type(obj[k]) == 'object'
      ];

      local nodeGroupsSpec(obj) = std.get(std.get(obj, 'list', {}), 'nodeGroups', {});

      local nodeGroupedKeys(obj) =
        local spec = nodeGroupsSpec(obj);
        std.set(std.flattenArrays([spec[title] for title in std.objectFields(spec)]));

      local neighborItems(obj) =
        local curated = curatedLinks(obj);
        local grouped = nodeGroupedKeys(obj);
        filterItems(obj, '', [
          { link: obj[k]._queryPath, text: k }
          for k in neighborKeys(obj)
          if isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated) && !std.setMember(k, grouped)
        ] + linksItems(obj));

      local nodeGroups(obj) =
        local spec = nodeGroupsSpec(obj);
        local curated = curatedLinks(obj);
        [
          group
          for title in std.objectFields(spec)
          for group in [{
            title: title,
            items: filterItems(obj, title, [
              { link: obj[k]._queryPath, text: k }
              for k in spec[title]
              if std.objectHas(obj, k) && isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated)
            ]),
          }]
          if std.length(group.items) > 0
        ];

      local childGroups(obj) =
        local curated = curatedLinks(obj);
        [
          group
          for k in neighborKeys(obj)
          if !isNode(obj[k])
          for parent in groupByParent(k, [item for item in collectNeighbors(obj[k]) if !std.setMember(item.link, curated)])
          for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
          if std.length(group.items) > 0
        ];

      local orderGroups(groups, order) =
        local rank = { [order[i]]: i for i in std.range(0, std.length(order) - 1) };
        local keyed = [
          { group: groups[i], key: std.get(rank, groups[i].title, std.length(order) + i) }
          for i in std.range(0, std.length(groups) - 1)
        ];
        [entry.group for entry in std.sort(keyed, function(entry) entry.key)];

      local neighborGroups(obj) =
        local list = std.get(obj, 'list', {});
        local hidden = std.get(list, 'hiddenGroups', []);
        [
          group
          for group in orderGroups(linksGroups(obj) + childGroups(obj) + nodeGroups(obj), std.get(list, 'groupOrder', []))
          if !std.member(hidden, group.title)
        ];

      local safeGet(obj, path) =
        std.foldl(
          function(acc, k)
            if acc != null && std.isObject(acc) && std.objectHasAll(acc, k) then acc[k] else null,
          path,
          obj
        );

      local baseView = {
        local n = self,
        _view:: {
          fragment: error 'view requires a fragment',
          page: c.page {
            fragment:: n._view.fragment,
            breadcrumbs:: c.breadcrumbs { pathTemplate:: std.get($, '_pathTemplate', []), node:: $ },
          },
          html: html.manifestHtml(self.page),
        },
      };

      local listView = baseView {
        _view+:: {
          fragment: c.list {
            items:: neighborItems($),
            groups:: neighborGroups($),
            columns:: std.get(std.get($, 'list', {}), 'columns', 1),
          },
        },
      };

      local yamlView = baseView {
        _view+:: {
          fragment: c.yaml { data:: $.data },
        },
      };

      local columnValue(item, col) =
        if std.objectHasAll(col, 'value') then col.value(item) else safeGet(item, col.path);

      local isAlphanumeric(ch) =
        (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9');

      local labelWords(label) = [
        word
        for word in std.split(std.join('', [if isAlphanumeric(ch) then ch else ' ' for ch in std.stringChars(label)]), ' ')
        if word != ''
      ];

      local lowerCamelCase(label) =
        local parts = labelWords(std.toString(label));
        if std.length(parts) == 0 then ''
        else std.asciiLower(parts[0]) + std.join('', [std.asciiUpper(part[0]) + part[1:] for part in parts[1:]]);

      local columnKey(col) = std.get(col, 'key', lowerCamelCase(col.label));

      local projectItem(item, columns) = {
        [col.key]: value
        for col in columns
        for value in [columnValue(item, col)]
        if value != null
      };

      local tableView = baseView {
        data:: error 'table requires data',
        local table = std.get($, 'table', {}),
        local at = std.get(table, 'at', ['items']),
        local columns = [col { key: columnKey(col) } for col in std.get(table, 'columns', [])],
        local found = safeGet($.data, at),
        local dataItems = if std.isArray(found) then found else [],
        items: [projectItem(item, columns) for item in dataItems],
        local specs = std.get($, '_paramSpecs', []),
        local params = std.get($, '_params', {}),
        local droppedNames = [spec.name for spec in specs if std.member(['filter', 'sort', 'pagination'], std.get(spec, 'role', null))],
        local cleared = $ { _params: { [k]: params[k] for k in std.objectFields(params) if !std.member(droppedNames, k) } },
        _view+:: {
          fragment:
            c.table {
              items:: $.items,
              columns:: columns,
              rowLinks:: linkspecs.rowLinksFor($, std.get($, 'linkSpecs', []), at),
              pagination:: std.get(std.get($, 'links', {}), 'pagination', null),
              params:: c.params {
                paramSpecs:: specs,
                params:: params,
                open:: std.get(std.get(table, 'params', {}), 'open', true),
                clearHref:: if std.objectHasAll(cleared, '_queryPath') then cleared._queryPath else null,
              },
            },
        },
      };

      local treeView = baseView {
        _view+:: {
          fragment:
            local tree = std.get($, 'tree', {});
            c.resource {
              items:: neighborItems($),
              groups:: neighborGroups($),
              columns:: std.get(std.get($, 'list', {}), 'columns', 1),
              content:: c.tree {
                nodes:: std.get(tree, 'nodes', []),
                item:: std.get(tree, 'item', super.item),
              },
            },
        },
      };

      local resourceView = baseView {
        _view+:: {
          fragment: c.resource {
            data:: $.data,
            items:: neighborItems($),
            groups:: neighborGroups($),
            columns:: std.get(std.get($, 'list', {}), 'columns', 1),
            stacked:: std.get(std.get($, 'resource', {}), 'stacked', false),
          },
        },
      };

      local actionView = baseView {
        _view+:: {
          fragment: c.action {
            evaluationId:: std.get($, '_evaluationId', ''),
            evaluatedAt:: std.get($, '_evaluatedAt', ''),
            summary:: std.get($, '_summary', ''),
            paramSpecs:: std.get($, '_paramSpecs', []),
            params:: std.get($, '_params', {}),
            initialValues:: std.get($, '_paramInitialValues', {}),
            action:: std.get($, '_action', null),
          },
        },
      };

      local failureView = failure.withFailure {
        _view+:: {
          fragment: if $._failure != null then c.failure { failure:: $._failure } else super.fragment,
        },
      };

      local withNode = {
        view+: failureView,
        node: self.view + linkspecs.withLinkSpecs,
      };

      {
        default: { view: listView } + withNode,
        list: { view: listView, component: c.list } + withNode,
        table: { view: tableView, component: c.table } + withNode,
        tree: { view: treeView, component: c.tree } + withNode,
        yaml: { view: yamlView, component: c.yaml } + withNode,
        resource: { view: resourceView, component: c.resource } + withNode,
        action: { view: actionView, component: c.action } + withNode,
        failure: { view: failureView, component: c.failure },
        page: { component: c.page },
        breadcrumbs: { component: c.breadcrumbs },
      };

    function(browse)
      a.yaml.view {
        local n = self,
        datasource:: 'default',
        expr:: error 'Values requires expr',
        label:: error 'Values requires label',
        response:: browse.result(n.datasource, n.expr, std.get(n, 'from', 'now-5m'), std.get(n, 'to', 'now')),
        data: browse.labelValues(n.response, n.label),
      };
  local nodesLogsLib =
    local a =
      local failure =
        local isFailure(value) = std.isObject(value) && std.objectHas(value, '_failure');

        {
          isFailure: isFailure,
          withFailure: {
            _failure:: if isFailure(std.get(self, 'response')) then self.response._failure else null,
          },
        };
      local linkspecs =
        local url(u) = std.native('invoke:url')('format', [u]);

        local walk(current, remaining) =
          if std.length(remaining) == 0 then
            if std.type(current) == 'array' then current else [current]
          else
            local next =
              if std.type(current) == 'object' then std.get(current, remaining[0], null)
              else null;
            if next == null then []
            else if std.type(next) == 'array' then
              std.flatMap(function(item) walk(item, remaining[1:]), next)
            else
              walk(next, remaining[1:]);

        local itemPath(item, path) =
          std.foldl(
            function(acc, seg) if std.type(acc) == 'object' then std.get(acc, seg, null) else null,
            path,
            item
          );

        local keyLabels(keySegs, item) = [
          if std.objectHas(seg, 'const') then seg.const else std.toString(itemPath(item, seg.path))
          for seg in keySegs
        ];

        local nestEntries(entries, depth) =
          local nestGroup(group) =
            local ending = [e for e in group if std.length(e.labels) == depth + 1];
            local deeper = [e for e in group if std.length(e.labels) > depth + 1];
            if std.length(deeper) == 0 then ending[std.length(ending) - 1].value
            else if std.length(ending) == 0 then nestEntries(deeper, depth + 1)
            else ending[std.length(ending) - 1].value + nestEntries(deeper, depth + 1);
          local sorted = std.sort(entries, function(e) e.labels[depth]);
          local n = std.length(sorted);
          local starts = [i for i in std.range(0, n - 1) if i == 0 || sorted[i].labels[depth] != sorted[i - 1].labels[depth]];
          local bounds = starts + [n];
          {
            [sorted[bounds[j]].labels[depth]]: nestGroup(sorted[bounds[j]:bounds[j + 1]])
            for j in std.range(0, std.length(starts) - 1)
          };

        local splitPrefix(valueSegs) =
          if std.length(valueSegs) == 0 then { prefix: [], suffix: [] }
          else if std.objectHas(valueSegs[0], 'param') || std.objectHas(valueSegs[0], 'path') then { prefix: [], suffix: valueSegs }
          else
            local rest = splitPrefix(valueSegs[1:]);
            { prefix: [valueSegs[0]] + rest.prefix, suffix: rest.suffix };

        local originValue(node, name) =
          if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else node[name];

        local resolveBase(root, node, prefixSegs) =
          std.foldl(
            function(acc, seg)
              if std.objectHas(seg, 'const') then acc[seg.const]
              else acc[seg.origin](std.toString(originValue(node, seg.origin))),
            prefixSegs,
            root
          );

        local resolveKey(spec, item) =
          if std.type(spec) == 'string' then spec
          else
            local raw = itemPath(item, spec.path);
            if std.objectHas(spec, 'transform') then spec.transform(raw) else raw;

        local resolveFromBase(base, item, suffixSegs) =
          std.foldl(
            function(acc, seg)
              if std.objectHas(seg, 'param') then
                acc[resolveKey(seg.param, item)](std.toString(itemPath(item, seg.path)))
              else if std.objectHas(seg, 'const') then
                acc[seg.const]
              else
                acc[resolveKey(seg, item)],
            suffixSegs,
            base
          );

        local resolvable(item, valueSegs) =
          std.all(
            [itemPath(item, seg.path) != null for seg in valueSegs if std.objectHas(seg, 'path')] +
            [
              itemPath(item, seg.param.path) != null
              for seg in valueSegs
              if std.objectHas(seg, 'param') && std.type(seg.param) == 'object'
            ]
          );

        local resolveLiteralSegment(node, item, seg) =
          if std.objectHas(seg, 'const') then seg.const
          else if std.objectHas(seg, 'origin') then std.toString(originValue(node, seg.origin))
          else resolveKey(seg, item);

        local resolveLiteralSegments(node, item, segs) =
          std.foldl(function(acc, seg) acc + resolveLiteralSegment(node, item, seg), segs, '');

        local resolveUrl(node, item, literal) =
          local query = std.get(literal, 'query', {});
          url({
            scheme: std.get(literal, 'scheme', null),
            host: resolveLiteralSegments(node, item, std.get(literal, 'host', [])),
            path: [resolveLiteralSegment(node, item, seg) for seg in std.get(literal, 'path', [])],
            params: { [k]: resolveLiteralSegments(node, item, query[k]) for k in std.objectFields(query) },
          });

        local urlSegments(literal) =
          std.get(literal, 'host', []) + std.get(literal, 'path', [])
          + std.flattenArrays([literal.query[k] for k in std.objectFields(std.get(literal, 'query', {}))]);

        local specEntries(node, spec, root) =
          if std.type(spec.value) == 'object' then
            local segs = urlSegments(spec.value);
            [
              if resolvable(item, segs)
              then { labels: keyLabels(spec.keys, item), value: resolveUrl(node, item, spec.value) }
              else null
              for item in walk(node.data, spec.at)
            ]
          else
            local split = splitPrefix(spec.value);
            local base = resolveBase(root, node, split.prefix);
            [
              if resolvable(item, spec.value)
              then { labels: keyLabels(spec.keys, item), value: resolveFromBase(base, item, split.suffix) }
              else null
              for item in walk(node.data, spec.at)
            ];

        local linksFromEntries(entriesPerSpec) =
          local entries = [e for entries in entriesPerSpec for e in entries if e != null];
          if std.length(entries) == 0 then {} else nestEntries(entries, 0);

        local buildLinks(node, specs, root=import 'root') =
          linksFromEntries([specEntries(node, spec, root) for spec in specs]);

        local rowLinksFor(node, specs, at) =
          local matches = [i for i in std.range(0, std.length(specs) - 1) if specs[i].at == at];
          if std.length(matches) == 0 then []
          else
            local entries =
              if std.objectHasAll(node, '_linkEntries') then node._linkEntries[matches[0]]
              else specEntries(node, specs[matches[0]], import 'root');
            [if e == null then null else e.value for e in entries];

        {
          buildLinks: buildLinks,
          rowLinksFor: rowLinksFor,
          withLinkSpecs: {
            linkSpecs:: [],
            _linkEntries:: [specEntries(self, spec, import 'root') for spec in self.linkSpecs],
            links: linksFromEntries(self._linkEntries),
          },
        };
      local c = {
        list:
          local style = |||
            @scope (.list) {
              :scope {
                font-family: monospace;
                display: inline-flex;
                flex-direction: column;
                gap: 0.25em;
              }
              a {
                color: var(--primary-color);
                border-radius: 0.5em;
              }
              a:hover {
                text-decoration: none;
              }
              a:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              ul {
                list-style: none;
                margin: 0;
                padding: 0;
              }
              :scope.columns {
                flex-direction: row;
                flex-wrap: wrap;
                align-items: flex-start;
              }
              .list-column {
                display: flex;
                flex-direction: column;
                gap: 0.25em;
              }
            }
          |||;

          local itemList = {
            local c = self,
            items:: error 'ItemList requires items',
            html: {
              element: 'ul',
              children: [
                {
                  element: 'li',
                  children: [{
                    element: 'a',
                    attributes: { href: item.link } + (
                      if std.get(item, 'external', false)
                      then { target: '_blank', rel: 'noopener noreferrer' }
                      else {}
                    ),
                    children: [item.text],
                  }],
                }
                for item in c.items
              ],
            },
          };

          local card = {
            local c = self,
            title:: null,
            items:: error 'Card requires items',
            lines:: std.length(c.items) + (if c.title == null then 0 else 1),
            html: {
              element: 'nav',
              attributes: { class: 'card' },
              children:
                (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                + [itemList { items:: c.items }],
            },
          };

          local column = {
            local c = self,
            cards:: error 'Column requires cards',
            html: {
              element: 'div',
              attributes: { class: 'list-column' },
              children: [card.html for card in c.cards],
            },
          };

          local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

          local distribute(cards, count) =
            local target = lineCount(cards) / count;
            std.foldl(
              function(columns, card)
                local last = columns[std.length(columns) - 1];
                if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                then columns + [[card]]
                else columns[:std.length(columns) - 1] + [last + [card]],
              cards,
              [[]]
            );

          {
            local c = self,
            items:: error 'List requires items',
            groups:: [],
            columns:: 1,
            style:: '',
            local cards =
              (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
              + [card { title:: group.title, items:: group.items } for group in c.groups],
            html: [
              { element: 'style', children: [style] },
              {
                element: 'aside',
                attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                children:
                  if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                  else [card.html for card in cards],
              },
            ],
          },
        table:
          local style = |||
            @scope (.table-card) {
              :scope.card {
                padding: 0.25em;
              }
              :scope {
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.5em;
              }
            }
            @scope (.table) {
              :scope {
                border-collapse: separate;
                border-spacing: 0;
                font-family: monospace;
              }
              th {
                color: var(--primary-color);
                font-weight: bold;
                padding: 0.3em 0.4em;
                cursor: pointer;
                user-select: none;
                white-space: nowrap;
              }
              th:hover {
                text-decoration: underline;
              }
              th.sort-asc::after {
                content: ' ↑';
              }
              th.sort-desc::after {
                content: ' ↓';
              }
              td {
                padding: 0;
                border-top: 2px solid transparent;
                border-bottom: 2px solid transparent;
              }
              td:first-child {
                border-left: 2px solid transparent;
              }
              td:last-child {
                border-right: 2px solid transparent;
              }
              td > * {
                display: block;
                box-sizing: border-box;
                height: 100%;
                padding: 0.3em 0.4em;
              }
              td > a {
                text-decoration: none;
                color: var(--on-background-color);
              }
              tbody tr:has(a):hover {
                background-color: var(--container-low-color);
              }
              tbody tr:has(a:focus) td {
                background-color: var(--container-low-color);
                border-color: var(--primary-color);
              }
              tbody tr:has(a:focus) td:first-child {
                border-radius: 0.8em 0 0 0.8em;
              }
              tbody tr:has(a:focus) td:last-child {
                border-radius: 0 0.8em 0.8em 0;
              }
              td > a:focus {
                outline: none;
              }
              td.empty {
                text-align: center;
                opacity: 0.6;
              }
            }
            @scope (.table-pagination) {
              :scope {
                display: flex;
                align-items: stretch;
                width: fit-content;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                overflow: hidden;
                background: var(--container-low-color);
                font-family: monospace;
              }
              a, span.disabled {
                display: flex;
                align-items: center;
                justify-content: center;
                line-height: 1;
                width: 2.6rem;
                height: 2.6rem;
                font-size: 1.4em;
                border-right: 1px solid var(--border-color);
                text-decoration: none;
                color: var(--on-background-color);
              }
              a:last-child, span.disabled:last-child {
                border-right: none;
              }
              a:hover {
                background-color: var(--background-color);
              }
              span.disabled {
                opacity: 0.4;
              }
            }
          |||;

          local sortScript = |||
            (function () {
              if (window.__tableSortBound) return;
              window.__tableSortBound = true;

              var observer = null;

              function headers(table) {
                return Array.prototype.slice.call(table.querySelectorAll('thead th'));
              }

              function cellText(row, i) {
                var td = row.children[i];
                return td ? td.textContent.trim() : '';
              }

              function compare(a, b) {
                var na = Number(a);
                var nb = Number(b);
                if (a !== '' && b !== '' && !isNaN(na) && !isNaN(nb)) return na - nb;
                return a.localeCompare(b);
              }

              function apply(table) {
                var ths = headers(table);
                ths.forEach(function (th) { th.classList.remove('sort-asc', 'sort-desc'); });
                var tbody = table.querySelector('tbody');
                if (!tbody || tbody.querySelector('td.empty')) return;
                var rows = Array.prototype.slice.call(tbody.querySelectorAll('tr'));
                rows.forEach(function (r, idx) { if (r.dataset.order === undefined) r.dataset.order = String(idx); });
                var key = window.hashParams.get('sort');
                var desc = window.hashParams.get('dir') === 'desc';
                var i = -1;
                ths.forEach(function (th, idx) { if (th.dataset.col === key) i = idx; });
                if (i >= 0) ths[i].classList.add(desc ? 'sort-desc' : 'sort-asc');
                rows.sort(function (a, b) {
                  if (i < 0) return Number(a.dataset.order) - Number(b.dataset.order);
                  var r = compare(cellText(a, i), cellText(b, i));
                  return desc ? -r : r;
                });
                rows.forEach(function (r) { tbody.appendChild(r); });
              }

              function applyAll() {
                if (observer) observer.disconnect();
                document.querySelectorAll('table.table').forEach(apply);
                if (observer) {
                  var target = document.getElementById('node') || document.body;
                  if (target) observer.observe(target, { childList: true, subtree: true });
                }
              }

              document.addEventListener('click', function (e) {
                var th = e.target.closest ? e.target.closest('th') : null;
                if (!th || !th.dataset.col) return;
                var table = th.closest('table.table');
                if (!table) return;
                var key = th.dataset.col;
                var curKey = window.hashParams.get('sort');
                var curDesc = window.hashParams.get('dir') === 'desc';
                if (curKey !== key) {
                  window.hashParams.set('sort', key);
                  window.hashParams.remove('dir');
                } else if (!curDesc) {
                  window.hashParams.set('dir', 'desc');
                } else {
                  window.hashParams.remove('sort');
                  window.hashParams.remove('dir');
                }
                applyAll();
              });

              function init() {
                observer = new MutationObserver(applyAll);
                applyAll();
              }

              if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
              else init();
            })();
          |||;

          local slug(label) = std.asciiLower(std.strReplace(std.toString(label), ' ', '-'));

          local cellText(item, col) =
            local val = std.get(item, col.key, null);
            if val == null then '' else std.toString(val);

          local rowHref(target) =
            if std.type(target) == 'object' && std.objectHasAll(target, '_queryPath')
            then target._queryPath
            else null;

          local cell = {
            local c = self,
            item:: error 'Cell requires item',
            col:: error 'Cell requires col',
            href:: null,
            first:: true,
            local text = cellText(c.item, c.col),
            html:
              if c.href == null then
                { element: 'span', children: [text] }
              else
                { element: 'a', attributes: { href: c.href } + (if c.first then {} else { tabindex: '-1' }), children: [text] },
          };

          local emptyRow = {
            local c = self,
            columnCount:: error 'EmptyRow requires columnCount',
            html: {
              element: 'tr',
              children: [{
                element: 'td',
                attributes: { class: 'empty', colspan: std.max(1, c.columnCount) },
                children: [{ element: 'span', children: ['No items'] }],
              }],
            },
          };

          local navLink = {
            local c = self,
            icon:: error 'NavLink requires icon',
            title:: error 'NavLink requires title',
            href:: null,
            html:
              if c.href == null then
                { element: 'span', attributes: { class: 'disabled', title: c.title }, children: [c.icon] }
              else
                { element: 'a', attributes: { href: c.href, title: c.title }, children: [c.icon] },
          };

          local paginationDirections = [
            { key: 'first', icon: '«', title: 'First page' },
            { key: 'prev', icon: '‹', title: 'Previous page' },
            { key: 'next', icon: '›', title: 'Next page' },
            { key: 'last', icon: '»', title: 'Last page' },
          ];

          local paginationNav = {
            local c = self,
            pagination:: null,
            local links = if c.pagination == null then {} else c.pagination,
            visible:: std.length(std.objectFields(links)) > 0,
            html: {
              element: 'div',
              attributes: { class: 'table-pagination' },
              children: [
                local target = std.get(links, dir.key, null);
                (navLink {
                   icon:: dir.icon,
                   title:: dir.title,
                   href:: if target == null then null else target._queryPath,
                 }).html
                for dir in paginationDirections
              ],
            },
          };

          {
            local c = self,
            items:: error 'Table requires items',
            columns:: [],
            rowLinks:: [],
            pagination:: null,
            params:: null,
            local rows = if std.isArray(c.items) then c.items else [],
            local nav = paginationNav { pagination:: c.pagination },
            html: [
              { element: 'style', children: [style] },
            ] + (if c.params != null && c.params.visible then [c.params] else []) + [
              {
                element: 'div',
                attributes: { class: 'card table-card' },
                children: [
                  {
                    element: 'table',
                    attributes: { class: 'table' },
                    children: [
                      {
                        element: 'thead',
                        children: [{
                          element: 'tr',
                          children: [
                            { element: 'th', attributes: { 'data-col': slug(col.label) }, children: [col.label] }
                            for col in c.columns
                          ],
                        }],
                      },
                      {
                        element: 'tbody',
                        children:
                          if std.length(rows) == 0 then [emptyRow { columnCount:: std.length(c.columns) }]
                          else [
                            local item = rows[r];
                            local href = rowHref(if r < std.length(c.rowLinks) then c.rowLinks[r] else null);
                            {
                              element: 'tr',
                              children: [
                                { element: 'td', children: [cell { item:: item, col:: c.columns[i], href:: href, first:: i == 0 }] }
                                for i in std.range(0, std.length(c.columns) - 1)
                              ],
                            }
                            for r in std.range(0, std.length(rows) - 1)
                          ],
                      },
                    ],
                  },
                ] + (if nav.visible then [nav.html] else []),
              },
              { element: 'script', children: [{ html: sortScript }] },
            ],
          },
        tree:
          local style = |||
            @scope (.tree) {
              :scope {
                font-family: monospace;
                display: block;
                overflow-x: auto;
                line-height: 1.3;
              }
              ul {
                list-style: none;
                margin: 0;
                padding: 0;
              }
              li {
                white-space: pre;
              }
              a {
                color: var(--primary-color);
              }
              a:hover {
                text-decoration: none;
              }
              .prefix {
                opacity: 0.4;
                user-select: none;
              }
              .detail {
                opacity: 0.55;
                margin-left: 0.75em;
                font-size: 0.85em;
              }
            }
          |||;

          local link = {
            local c = self,
            node:: error 'Link requires a node',
            html: {
              element: 'a',
              attributes: { href: c.node.link },
              children: [c.node.text],
            },
          };

          local rowsOf(nodes, indent, root) = std.flatMap(
            function(i)
              local node = nodes[i];
              local last = i == std.length(nodes) - 1;
              [{
                node: node,
                prefix: if root then '' else indent + (if last then '╰─ ' else '├─ '),
              }] + rowsOf(
                std.get(node, 'children', []),
                if root then '' else indent + (if last then '   ' else '│  '),
                false,
              ),
            std.range(0, std.length(nodes) - 1)
          );

          local row = {
            local c = self,
            prefix:: error 'Row requires a prefix',
            item:: error 'Row requires an item',
            html: {
              element: 'li',
              children: [
                { element: 'span', attributes: { class: 'prefix' }, children: [c.prefix] },
                c.item,
              ],
            },
          };

          local rowList = {
            local c = self,
            rows:: error 'RowList requires rows',
            item:: error 'RowList requires an item',
            html: {
              element: 'ul',
              children: [
                row { prefix:: r.prefix, item:: c.item { node:: r.node } }
                for r in c.rows
              ],
            },
          };

          {
            local c = self,
            nodes:: error 'Tree requires nodes',
            item:: link,
            html: [
              { element: 'style', children: [style] },
              {
                element: 'section',
                attributes: { class: 'tree card' },
                children: [rowList { rows:: rowsOf(c.nodes, '', true), item:: c.item }],
              },
            ],
          },
        yaml:
          local yaml = {
            local c = self,

            indent(depth)::
              std.join('', std.makeArray(depth * 2, function(_) ' ')),

            scalar(v)::
              if std.type(v) == 'null' then 'null'
              else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
              else if std.type(v) == 'object' then '{}'
              else if std.type(v) == 'array' then '[]'
              else '%s' % v,

            at(links, k)::
              if std.isObject(links) && std.isString(k) then std.get(links, k, null)
              else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
              else null,

            href(target)::
              if std.isString(target) then target
              else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
              else null,

            link(target, children, style)::
              local href = c.href(target);
              if href == null then { element: 'span', attributes: { style: style }, children: children }
              else { element: 'a', attributes: { href: href, style: style }, children: children },

            key(k, target)::
              c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

            value(v, target)::
              if c.href(target) == null then c.scalar(v)
              else c.link(target, [c.scalar(v)], 'color: inherit'),

            isMultiline(v)::
              std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

            leaf:: {
              local l = self,
              prefix:: [],
              data:: error 'leaf requires data',
              target:: null,
              depth:: 0,
              html:
                if !c.isMultiline(l.data) then
                  [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                else
                  local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                  local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                  local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                  [{ element: 'div', children: l.prefix + [indicator] }] + [
                    { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                    for line in lines
                  ],
            },

            isLeaf(value)::
              !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

            mapLeaves(value, fn, path=[])::
              if c.isLeaf(value) then fn(path, value)
              else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
              else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

            row(key, value, links, depth, bullet)::
              if !c.isLeaf(value) then
                [{ element: 'div', children: [
                  c.indent(depth),
                  bullet,
                  c.key(key, null),
                  ':',
                ] }] + c.children(value, links, depth + 1)
              else
                (c.leaf {
                   prefix:: [
                     c.indent(depth),
                     bullet,
                     c.key(key, c.at(links, 'key')),
                     ': ',
                   ],
                   data:: value,
                   target:: c.at(links, 'value'),
                   depth:: depth,
                 }).html,

            children(value, links, depth)::
              if std.type(value) == 'object' then
                std.flatMap(
                  function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                  std.objectKeysValues(value)
                )
              else
                std.flatMap(
                  function(i)
                    local item = value[i];
                    local itemLinks = c.at(links, i);
                    if std.type(item) == 'object' then
                      local kvs = std.objectKeysValues(item);
                      c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                      std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                    else
                      (c.leaf {
                         prefix:: [c.indent(depth), '- '],
                         data:: item,
                         target:: c.at(itemLinks, 'value'),
                         depth:: depth,
                       }).html,
                  std.range(0, std.length(value) - 1)
                ),
          };

          local style = |||
            .yaml {
              white-space: pre-wrap;
              word-break: break-all;
            }
            .yaml a {
              text-decoration: none;
            }
            .yaml a:hover {
              text-decoration: underline;
            }
          |||;

          {
            local c = self,
            data:: error 'Yaml requires data',
            embeddedLinks:: null,
            mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
            html: [
              { element: 'style', children: [style] },
              { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
            ],
          },
        page:
          local pageStyle = |||
            * {
              margin: 0;
              padding: 0;
            }
            :root {
              color-scheme: light dark;
              --primary-color: light-dark(#0451a5, #569cd6);
              --error-color: light-dark(#c62828, #f48771);
              --on-background-color: light-dark(
                color-mix(in srgb, var(--primary-color) 12%, black),
                color-mix(in srgb, var(--primary-color) 12%, white)
              );
              --background-color: light-dark(
                color-mix(in srgb, var(--primary-color) 3%, white),
                color-mix(in srgb, var(--primary-color) 8%, black)
              );
              --container-low-color: light-dark(
                color-mix(in srgb, var(--primary-color) 8%, white),
                color-mix(in srgb, var(--primary-color) 15%, black)
              );
              --border-color: light-dark(
                color-mix(in srgb, var(--primary-color) 20%, white),
                color-mix(in srgb, var(--primary-color) 30%, black)
              );
            }
            body {
              background-color: var(--background-color);
              color: var(--on-background-color);
              padding: 0.5em;
            }
            .card {
              display: inline-block;
              border: 1px solid var(--border-color);
              border-radius: 0.5em;
              padding: 0.75em;
            }
            .deck {
              display: contents;
            }
            .deck:has(.breadcrumbs),
            .deck:has(.card ~ .card),
            .deck:has(.list):has(.yaml) {
              display: inline-flex;
              flex-direction: column;
              align-items: flex-start;
              gap: 0.25em;
              border: 1px solid var(--border-color);
              border-radius: 0.5em;
              padding: 0.25em;
            }
          |||;

          local hashScript = |||
            (function () {
              if (window.hashParams) return;

              function read() {
                return new URLSearchParams(window.location.hash.slice(1));
              }

              function serialize(p) {
                var parts = [];
                p.forEach(function (value, key) {
                  parts.push(value === '' ? encodeURIComponent(key) : encodeURIComponent(key) + '=' + encodeURIComponent(value));
                });
                return parts.join('&');
              }

              function write(p) {
                var s = serialize(p);
                var base = window.location.pathname + window.location.search;
                history.replaceState(null, '', s ? base + '#' + s : base);
              }

              window.hashParams = {
                get: function (key) {
                  return read().get(key);
                },
                has: function (key) {
                  return read().has(key);
                },
                set: function (key, value) {
                  var p = read();
                  if (value === null || value === undefined) p.delete(key);
                  else p.set(key, value);
                  write(p);
                },
                remove: function (key) {
                  this.set(key, null);
                },
              };
            })();
          |||;
          local navScript = |||
            (function () {
              if (typeof HTMLElement === 'undefined') return;

              var GROUPS = [
                { key: 'breadcrumbs', title: 'breadcrumbs' },
                { key: 'links', title: 'links' },
                { key: 'table', title: 'table' },
              ];

              function scrapeItems() {
                var items = [];
                document.querySelectorAll('.breadcrumbs a[href]').forEach(function (a) {
                  var text = a.textContent.trim();
                  if (text) items.push({ text: text, link: a.href, group: 'breadcrumbs' });
                });
                document.querySelectorAll('.list a[href]').forEach(function (a) {
                  var text = a.textContent.trim();
                  if (text) items.push({ text: text, link: a.href, group: 'links' });
                });
                document.querySelectorAll('.table tbody tr').forEach(function (tr) {
                  var a = tr.querySelector('a[href]');
                  if (!a) return;
                  var text = Array.prototype.map
                    .call(tr.querySelectorAll('td'), function (td) { return td.textContent.trim(); })
                    .filter(Boolean)
                    .join('  ');
                  if (text) items.push({ text: text, link: a.href, group: 'table' });
                });
                return items;
              }

              function isBoundary(ch) {
                return ch === undefined || /[\s_\/\-.]/.test(ch);
              }

              function fuzzyScore(query, text) {
                if (!query) return 0;
                var q = query.toLowerCase();
                var t = text.toLowerCase();
                var score = 0;
                var qi = 0;
                var prev = -2;
                for (var ti = 0; ti < t.length && qi < q.length; ti++) {
                  if (t[ti] === q[qi]) {
                    score += ti === prev + 1 ? 3 : 1;
                    if (isBoundary(t[ti - 1])) score += 2;
                    prev = ti;
                    qi++;
                  }
                }
                return qi === q.length ? score : -1;
              }

              function rank(query, items) {
                if (!query) return items.slice();
                var scored = [];
                for (var i = 0; i < items.length; i++) {
                  var s = fuzzyScore(query, items[i].text);
                  if (s >= 0) scored.push({ item: items[i], score: s, index: i });
                }
                scored.sort(function (a, b) { return b.score - a.score || a.index - b.index; });
                return scored.map(function (e) { return e.item; });
              }

              var template = `
                <style>
                  :host { font-family: monospace; }
                  dialog {
                    border: 1px solid var(--border-color);
                    border-radius: 0.5em;
                    background: var(--background-color);
                    color: var(--on-background-color);
                    padding: 0;
                    width: min(90vw, 42em);
                    margin-top: 12vh;
                    box-shadow: 0 0.5em 2em rgba(0, 0, 0, 0.35);
                  }
                  dialog::backdrop { background: rgba(0, 0, 0, 0.4); }
                  input {
                    width: 100%;
                    box-sizing: border-box;
                    font: inherit;
                    padding: 0.6em 0.75em;
                    border: none;
                    border-bottom: 1px solid var(--border-color);
                    background: transparent;
                    color: inherit;
                    outline: none;
                  }
                  ul { list-style: none; margin: 0; padding: 0.25em; max-height: 50vh; overflow-y: auto; }
                  li {
                    padding: 0.35em 0.5em;
                    border-radius: 0.25em;
                    cursor: pointer;
                    white-space: nowrap;
                    overflow: hidden;
                    text-overflow: ellipsis;
                  }
                  li.selected { background: var(--container-low-color); }
                  li.empty { opacity: 0.6; cursor: default; }
                  li.group {
                    cursor: default;
                    padding: 0.5em 0.5em 0.15em;
                    opacity: 0.5;
                    font-size: 0.85em;
                    text-transform: uppercase;
                    letter-spacing: 0.05em;
                  }
                  li.group:first-child { padding-top: 0.15em; }
                </style>
                <dialog part="modal">
                  <input type="text" autocomplete="off" spellcheck="false" placeholder="Jump to…" />
                  <ul></ul>
                </dialog>
              `;

              class QuickNav extends HTMLElement {
                connectedCallback() {
                  if (!this.shadowRoot) this.attachShadow({ mode: 'open' });
                  this.shadowRoot.innerHTML = template;
                  this.modal = this.shadowRoot.querySelector('dialog');
                  this.input = this.shadowRoot.querySelector('input');
                  this.results = this.shadowRoot.querySelector('ul');
                  this.items = [];
                  this.matches = [];
                  this.itemEls = [];
                  this.selected = 0;

                  this.input.addEventListener('input', function () {
                    this.selected = 0;
                    this.render();
                  }.bind(this));

                  this.modal.addEventListener('keydown', this.onKeydown.bind(this));
                  this.modal.addEventListener('click', function (e) {
                    if (e.target === this.modal) this.closeModal();
                  }.bind(this));
                  this.modal.addEventListener('close', function () {
                    window.hashParams.remove('quick-nav');
                  });

                  if (!window.__quickNavBound) {
                    window.__quickNavBound = true;
                    document.addEventListener('keydown', function (e) {
                      if (e.key !== '/' || e.metaKey || e.ctrlKey || e.altKey) return;
                      var el = document.activeElement;
                      while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
                      var tag = el && el.tagName;
                      if (tag === 'INPUT' || tag === 'TEXTAREA' || (el && el.isContentEditable)) return;
                      var nav = document.querySelector('quick-nav');
                      if (nav && !nav.isOpen()) {
                        e.preventDefault();
                        nav.openModal();
                      }
                    }, true);
                  }

                  if (window.hashParams.has('quick-nav')) {
                    requestAnimationFrame(function () { this.openModal(); }.bind(this));
                  }
                }

                isOpen() {
                  return !!(this.modal && this.modal.open);
                }

                openModal() {
                  this.items = scrapeItems();
                  this.input.value = '';
                  this.selected = 0;
                  this.render();
                  this.modal.showModal();
                  this.input.focus();
                  window.hashParams.set('quick-nav', '');
                }

                closeModal() {
                  if (this.modal.open) this.modal.close();
                }

                onKeydown(e) {
                  if (e.key === 'ArrowDown') {
                    e.preventDefault();
                    this.move(1);
                  } else if (e.key === 'ArrowUp') {
                    e.preventDefault();
                    this.move(-1);
                  } else if (e.key === 'Enter') {
                    e.preventDefault();
                    this.choose(e.shiftKey);
                  }
                }

                move(delta) {
                  if (this.matches.length === 0) return;
                  this.selected = (this.selected + delta + this.matches.length) % this.matches.length;
                  this.highlight();
                }

                choose(keepOpen) {
                  var match = this.matches[this.selected];
                  if (!match) return;
                  window.hashParams.remove('quick-nav');
                  var url = new URL(match.link, window.location.href);
                  url.hash = keepOpen ? 'quick-nav' : '';
                  window.location.href = url.toString();
                }

                highlight() {
                  for (var i = 0; i < this.itemEls.length; i++) {
                    var on = i === this.selected;
                    this.itemEls[i].classList.toggle('selected', on);
                    if (on) this.itemEls[i].scrollIntoView({ block: 'nearest' });
                  }
                }

                render() {
                  var self = this;
                  var ranked = rank(this.input.value.trim(), this.items);
                  this.results.innerHTML = '';
                  this.matches = [];
                  this.itemEls = [];

                  GROUPS.forEach(function (group) {
                    var groupItems = ranked.filter(function (m) { return m.group === group.key; });
                    if (groupItems.length === 0) return;
                    var header = document.createElement('li');
                    header.className = 'group';
                    header.textContent = group.title;
                    self.results.appendChild(header);
                    groupItems.forEach(function (match) {
                      var index = self.matches.length;
                      self.matches.push(match);
                      var li = document.createElement('li');
                      li.textContent = match.text;
                      if (index === self.selected) li.classList.add('selected');
                      li.addEventListener('mousemove', function () {
                        self.selected = index;
                        self.highlight();
                      });
                      li.addEventListener('click', function () {
                        self.selected = index;
                        self.choose();
                      });
                      self.results.appendChild(li);
                      self.itemEls.push(li);
                    });
                  });

                  if (this.matches.length === 0) {
                    var empty = document.createElement('li');
                    empty.className = 'empty';
                    empty.textContent = 'No matches';
                    this.results.appendChild(empty);
                  }
                }
              }

              if (!customElements.get('quick-nav')) customElements.define('quick-nav', QuickNav);
            })();
          |||;

          {
            local c = self,
            fragment:: error 'HtmlPage requires a fragment',
            breadcrumbs:: { html: [] },
            html: [
              { doctype: 'html' },
              {
                element: 'html',
                children: [
                  {
                    element: 'head',
                    children: [
                      { element: 'style', children: [pageStyle] },
                      { element: 'script', children: [{ html: hashScript }] },
                    ],
                  },
                  {
                    element: 'body',
                    children: [
                      { element: 'div', attributes: { class: 'deck' }, children: [c.breadcrumbs, c.fragment] },
                      { element: 'quick-nav' },
                      { element: 'script', children: [{ html: navScript }] },
                    ],
                  },
                ],
              },
            ],
          },
        resource:
          local list =
            local style = |||
              @scope (.list) {
                :scope {
                  font-family: monospace;
                  display: inline-flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
                a {
                  color: var(--primary-color);
                  border-radius: 0.5em;
                }
                a:hover {
                  text-decoration: none;
                }
                a:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                ul {
                  list-style: none;
                  margin: 0;
                  padding: 0;
                }
                :scope.columns {
                  flex-direction: row;
                  flex-wrap: wrap;
                  align-items: flex-start;
                }
                .list-column {
                  display: flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
              }
            |||;

            local itemList = {
              local c = self,
              items:: error 'ItemList requires items',
              html: {
                element: 'ul',
                children: [
                  {
                    element: 'li',
                    children: [{
                      element: 'a',
                      attributes: { href: item.link } + (
                        if std.get(item, 'external', false)
                        then { target: '_blank', rel: 'noopener noreferrer' }
                        else {}
                      ),
                      children: [item.text],
                    }],
                  }
                  for item in c.items
                ],
              },
            };

            local card = {
              local c = self,
              title:: null,
              items:: error 'Card requires items',
              lines:: std.length(c.items) + (if c.title == null then 0 else 1),
              html: {
                element: 'nav',
                attributes: { class: 'card' },
                children:
                  (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                  + [itemList { items:: c.items }],
              },
            };

            local column = {
              local c = self,
              cards:: error 'Column requires cards',
              html: {
                element: 'div',
                attributes: { class: 'list-column' },
                children: [card.html for card in c.cards],
              },
            };

            local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

            local distribute(cards, count) =
              local target = lineCount(cards) / count;
              std.foldl(
                function(columns, card)
                  local last = columns[std.length(columns) - 1];
                  if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                  then columns + [[card]]
                  else columns[:std.length(columns) - 1] + [last + [card]],
                cards,
                [[]]
              );

            {
              local c = self,
              items:: error 'List requires items',
              groups:: [],
              columns:: 1,
              style:: '',
              local cards =
                (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
                + [card { title:: group.title, items:: group.items } for group in c.groups],
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'aside',
                  attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                  children:
                    if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                    else [card.html for card in cards],
                },
              ],
            };
          local yaml =
            local yaml = {
              local c = self,

              indent(depth)::
                std.join('', std.makeArray(depth * 2, function(_) ' ')),

              scalar(v)::
                if std.type(v) == 'null' then 'null'
                else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
                else if std.type(v) == 'object' then '{}'
                else if std.type(v) == 'array' then '[]'
                else '%s' % v,

              at(links, k)::
                if std.isObject(links) && std.isString(k) then std.get(links, k, null)
                else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
                else null,

              href(target)::
                if std.isString(target) then target
                else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
                else null,

              link(target, children, style)::
                local href = c.href(target);
                if href == null then { element: 'span', attributes: { style: style }, children: children }
                else { element: 'a', attributes: { href: href, style: style }, children: children },

              key(k, target)::
                c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

              value(v, target)::
                if c.href(target) == null then c.scalar(v)
                else c.link(target, [c.scalar(v)], 'color: inherit'),

              isMultiline(v)::
                std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

              leaf:: {
                local l = self,
                prefix:: [],
                data:: error 'leaf requires data',
                target:: null,
                depth:: 0,
                html:
                  if !c.isMultiline(l.data) then
                    [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                  else
                    local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                    local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                    local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                    [{ element: 'div', children: l.prefix + [indicator] }] + [
                      { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                      for line in lines
                    ],
              },

              isLeaf(value)::
                !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

              mapLeaves(value, fn, path=[])::
                if c.isLeaf(value) then fn(path, value)
                else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
                else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

              row(key, value, links, depth, bullet)::
                if !c.isLeaf(value) then
                  [{ element: 'div', children: [
                    c.indent(depth),
                    bullet,
                    c.key(key, null),
                    ':',
                  ] }] + c.children(value, links, depth + 1)
                else
                  (c.leaf {
                     prefix:: [
                       c.indent(depth),
                       bullet,
                       c.key(key, c.at(links, 'key')),
                       ': ',
                     ],
                     data:: value,
                     target:: c.at(links, 'value'),
                     depth:: depth,
                   }).html,

              children(value, links, depth)::
                if std.type(value) == 'object' then
                  std.flatMap(
                    function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                    std.objectKeysValues(value)
                  )
                else
                  std.flatMap(
                    function(i)
                      local item = value[i];
                      local itemLinks = c.at(links, i);
                      if std.type(item) == 'object' then
                        local kvs = std.objectKeysValues(item);
                        c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                        std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                      else
                        (c.leaf {
                           prefix:: [c.indent(depth), '- '],
                           data:: item,
                           target:: c.at(itemLinks, 'value'),
                           depth:: depth,
                         }).html,
                    std.range(0, std.length(value) - 1)
                  ),
            };

            local style = |||
              .yaml {
                white-space: pre-wrap;
                word-break: break-all;
              }
              .yaml a {
                text-decoration: none;
              }
              .yaml a:hover {
                text-decoration: underline;
              }
            |||;

            {
              local c = self,
              data:: error 'Yaml requires data',
              embeddedLinks:: null,
              mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
              html: [
                { element: 'style', children: [style] },
                { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
              ],
            };

          local style = |||
            .resource {
              display: flex;
              flex-wrap: wrap;
              align-items: flex-start;
              gap: 0.25em;
            }
            .resource > .yaml,
            .resource > .tree {
              flex: 1 1 0;
              min-width: 0;
            }
            .resource.stacked {
              flex-direction: column;
              flex-wrap: nowrap;
            }
            .resource.stacked > .yaml,
            .resource.stacked > .tree {
              flex: none;
            }
          |||;

          {
            local c = self,
            data:: error 'Resource requires data',
            content:: yaml { data:: c.data },
            items:: [],
            groups:: [],
            columns:: 1,
            stacked:: false,
            local links =
              if std.length(c.items) > 0 || std.length(c.groups) > 0 then
                [list { items:: c.items, groups:: c.groups, columns:: c.columns, style:: ' min-width: 8em;' }]
              else [],
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: if c.stacked then 'resource stacked' else 'resource' },
                children: if c.stacked then [c.content] + links else links + [c.content],
              },
            ],
          },
        failure:
          local style = |||
            @scope (.failure-card) {
              :scope.card {
                display: inline-flex;
                flex-direction: column;
                gap: 0.5em;
                padding: 0.75em 1em;
                border-color: var(--error-color);
                font-family: monospace;
              }
              .failure-title {
                margin: 0;
                color: var(--error-color);
                font-weight: bold;
              }
              .failure-message {
                margin: 0;
                white-space: pre-wrap;
                overflow-wrap: anywhere;
              }
            }
          |||;

          {
            local c = self,
            failure:: error 'Failure requires failure',
            local code = std.get(c.failure, 'code', null),
            local reason = std.get(c.failure, 'reason', null),
            local message = std.get(c.failure, 'message', null),
            local title = std.join(' ', [std.toString(part) for part in [code, reason] if part != null && part != '']),
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: 'card failure-card', role: 'alert' },
                children: [
                  { element: 'p', attributes: { class: 'failure-title' }, children: [if title == '' then 'Failure' else title] },
                ] + (
                  if message == null || message == '' then []
                  else [{ element: 'p', attributes: { class: 'failure-message' }, children: [std.toString(message)] }]
                ),
              },
            ],
          },
        breadcrumbs:
          local isVar(seg) = std.length(seg) > 0 && seg[0] == '$';
          local varName(seg) = std.substr(seg, 1, std.length(seg) - 1);
          local varValue(node, name) =
            if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else std.get(node, name, '');

          local style = |||
            @scope (.breadcrumbs) {
              :scope {
                font-family: monospace;
                display: flex;
                flex-wrap: wrap;
                align-items: center;
                gap: 0.4em;
                width: fit-content;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.5em 0.75em;
              }
              a {
                color: var(--primary-color);
                text-decoration: none;
                border-radius: 0.5em;
              }
              a:hover {
                text-decoration: underline;
              }
              a:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .key {
                opacity: 0.55;
              }
              .sep {
                opacity: 0.4;
              }
              .current {
                color: var(--on-background-color);
              }
            }
          |||;

          local crumbInner = {
            local c = self,
            name:: null,
            value:: error 'crumbInner requires value',
            html:
              if c.name == null then [c.value]
              else [{ element: 'span', attributes: { class: 'key' }, children: [c.name + '/'] }, c.value],
          };

          {
            local c = self,
            pathTemplate:: [],
            node:: {},
            local crumbs =
              std.foldl(
                function(acc, seg)
                  local entry =
                    if isVar(seg) then
                      local v = varName(seg);
                      local val = std.toString(varValue(c.node, v));
                      { url: acc.url + '/' + v + '/' + val, name: v, value: val }
                    else
                      { url: acc.url + '/' + seg, name: null, value: seg };
                  {
                    url: entry.url,
                    crumbs: acc.crumbs + [{ name: entry.name, value: entry.value, queryPath: entry.url }],
                  },
                c.pathTemplate,
                { url: '/root', crumbs: [{ name: null, value: 'root', queryPath: '/root' }] }
              ).crumbs,
            html:
              if std.length(c.pathTemplate) == 0 then []
              else [
                { element: 'style', children: [style] },
                {
                  element: 'nav',
                  attributes: { class: 'breadcrumbs' },
                  children: std.flattenArrays([
                    (if i > 0 then [{ element: 'span', attributes: { class: 'sep' }, children: ['›'] }] else []) +
                    [
                      if i == std.length(crumbs) - 1
                      then { element: 'span', attributes: { class: 'current' }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] }
                      else { element: 'a', attributes: { href: crumbs[i].queryPath }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] },
                    ]
                    for i in std.range(0, std.length(crumbs) - 1)
                  ]),
                },
              ],
          },
        action:
          local controlsLib =
            local text(value) = if value == null then null else std.toString(value);

            local option = {
              local c = self,
              value:: error 'option requires a value',
              selected:: false,
              html: {
                element: 'option',
                attributes: { value: c.value, selected: c.selected },
                children: [c.value],
              },
            };

            local numberControl = {
              local c = self,
              name:: error 'numberControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
              },
            };

            local textControl = {
              local c = self,
              name:: error 'textControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'text', name: c.name, value: c.value },
              },
            };

            local selectControl = {
              local c = self,
              name:: error 'selectControl requires a name',
              options:: error 'selectControl requires options',
              value:: null,
              local current = if c.value == null then '' else std.toString(c.value),
              html: {
                element: 'select',
                attributes: { name: c.name },
                children: [
                  option { value:: v, selected:: v == current }
                  for v in [''] + c.options
                ],
              },
            };

            local multiSelectControl = {
              local c = self,
              name:: error 'multiSelectControl requires a name',
              options:: error 'multiSelectControl requires options',
              value:: null,
              local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
              html: {
                element: 'select',
                attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                children: [
                  option { value:: v, selected:: std.member(current, v) }
                  for v in c.options
                ],
              },
            };

            local repeatedTextControl = {
              local c = self,
              name:: error 'repeatedTextControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
              ],
            };

            local hiddenControl = {
              local c = self,
              name:: error 'hiddenControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
              ],
            };

            local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

            local itemSpec(spec) =
              local items = std.get(spec, 'items', 'string');
              if std.isObject(items) then items else { type: items };

            local scalarTypes = ['number', 'string', 'boolean'];

            local scalarControl = {
              local c = self,
              spec:: error 'scalarControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(c.spec),
              html:
                if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                else (textControl { name:: c.name, value:: c.value }).html,
            };

            local arrayControl = {
              local c = self,
              spec:: error 'arrayControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(itemSpec(c.spec)),
              html:
                if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                else (repeatedTextControl { name:: c.name, value:: c.value }).html,
            };

            {
              scalarTypes: scalarTypes,
              scalarControl: scalarControl,
              arrayControl: arrayControl,
              hiddenControl: hiddenControl,
            };
          local script = |||
            function isDirty(controls) {
              return Array.prototype.some.call(controls, function (control) {
                if (control.options) {
                  const defaultIndex = Array.prototype.findIndex.call(control.options, function (option) {
                    return option.defaultSelected;
                  });
                  return control.selectedIndex !== Math.max(defaultIndex, 0);
                }
                return control.value !== control.defaultValue;
              });
            }

            if (typeof HTMLElement !== 'undefined') {
              class ActionCard extends HTMLElement {
                connectedCallback() {
                  this.update = this.update.bind(this);
                  this.addEventListener('input', this.update);
                  this.addEventListener('change', this.update);
                  window.addEventListener('pageshow', this.update);
                  this.update();
                }

                disconnectedCallback() {
                  window.removeEventListener('pageshow', this.update);
                }

                update() {
                  const apply = this.querySelector('form.apply button');
                  if (!apply) return;
                  apply.disabled = isDirty(this.querySelectorAll('form.params input, form.params select'));
                }
              }

              if (!customElements.get('action-card')) customElements.define('action-card', ActionCard);
            }

            if (typeof module !== 'undefined' && module.exports) {
              module.exports = { isDirty };
            }
          |||;

          local style = |||
            @scope (.action) {
              :scope {
                font-family: monospace;
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.75em;
                padding: 0.5em;
              }
              p {
                margin: 0;
              }
              form {
                margin: 0;
              }
              form.params {
                display: flex;
                flex-direction: column;
                gap: 0.5em;
              }
              label {
                display: flex;
                align-items: baseline;
                gap: 0.75em;
              }
              input, select {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 0.6em;
              }
              input:focus, select:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .issue {
                color: var(--error-color);
              }
              .issue.hint {
                color: inherit;
                opacity: 0.6;
              }
              .planned {
                opacity: 0.6;
              }
              .buttons {
                display: flex;
                gap: 0.5em;
                align-self: flex-end;
              }
              button {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.4em 1em;
                cursor: pointer;
              }
              button:hover {
                color: var(--primary-color);
                border-color: var(--primary-color);
              }
              button:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              button:disabled {
                opacity: 0.4;
                cursor: not-allowed;
              }
              button:disabled:hover {
                color: var(--on-background-color);
                border-color: var(--border-color);
              }
            }
          |||;

          local paramsFormId = 'action-params';

          local planned = {
            local c = self,
            at:: error 'planned requires at',
            html: {
              element: 'p',
              attributes: { class: 'planned' },
              children: [
                'Planned ',
                { element: 'time', attributes: { datetime: c.at }, children: [std.strReplace(std.substr(c.at, 0, 19), 'T', ' ')] },
              ],
            },
          };

          local issue = {
            local c = self,
            message:: error 'issue requires a message',
            hint:: false,
            html: {
              element: 'p',
              attributes: { class: if c.hint then 'issue hint' else 'issue' },
              children: [c.message],
            },
          };

          local field = {
            local c = self,
            spec:: error 'field requires a spec',
            params:: {},
            initialValues:: {},
            issues:: [],
            local name = c.spec.name,
            local present = std.objectHas(c.params, name),
            local initial = std.objectHas(c.initialValues, name),
            local value = if present then c.params[name] else if initial then c.initialValues[name] else null,
            html:
              if std.member(controlsLib.scalarTypes, c.spec.type) then [{
                element: 'label',
                children: [
                  { element: 'span', children: [name] },
                  controlsLib.scalarControl { spec:: c.spec, value:: value },
                ],
              }] + [
                issue { message:: i.message, hint:: !present }
                for i in c.issues
                if present || !initial
              ]
              else controlsLib.hiddenControl { name:: name, value:: value },
          };

          local paramsForm = {
            local c = self,
            paramSpecs:: [],
            params:: {},
            initialValues:: {},
            issues:: [],
            html: {
              element: 'form',
              attributes: { id: paramsFormId, class: 'params', method: 'get', autocomplete: 'off' },
              children: [
                field {
                  spec:: spec,
                  params:: c.params,
                  initialValues:: c.initialValues,
                  issues:: [i for i in c.issues if std.get(i, 'param', null) == spec.name],
                }
                for spec in c.paramSpecs
              ],
            },
          };

          local planButton = {
            html: {
              element: 'button',
              attributes: { type: 'submit', form: paramsFormId },
              children: ['Plan'],
            },
          };

          local applyForm = {
            local c = self,
            evaluationId:: error 'applyForm requires an evaluationId',
            label:: 'Apply',
            html: {
              element: 'form',
              attributes: { class: 'apply', method: 'post', action: '/exec' },
              children: [
                { element: 'input', attributes: { type: 'hidden', name: 'evaluationId', value: c.evaluationId } },
                { element: 'button', attributes: { type: 'submit' }, children: [c.label] },
              ],
            },
          };

          {
            local c = self,
            evaluationId:: error 'Action requires an evaluationId',
            evaluatedAt:: '',
            summary:: '',
            label:: 'Apply',
            paramSpecs:: [],
            params:: {},
            initialValues:: {},
            action:: null,
            local hasParams = std.length(c.paramSpecs) > 0,
            local issues = if c.action != null && std.objectHas(c.action, 'issues') then c.action.issues else [],
            local applicable = c.action != null && !std.objectHas(c.action, 'issues'),
            local paramNames = [spec.name for spec in c.paramSpecs if std.member(controlsLib.scalarTypes, spec.type)],
            local formIssues = [i for i in issues if !std.member(paramNames, std.get(i, 'param', null))],
            html: [
              { element: 'style', children: [style] },
            ] + (if hasParams then [{ element: 'script', children: [{ html: script }] }] else []) + [
              {
                element: 'action-card',
                attributes: { class: 'action card' },
                children:
                  (if c.summary != '' then [{ element: 'p', children: [c.summary] }] else []) +
                  (if c.evaluatedAt != '' then [planned { at:: c.evaluatedAt }] else []) +
                  [
                    issue { message:: if std.objectHas(i, 'param') then '%s: %s' % [i.param, i.message] else i.message }
                    for i in formIssues
                  ] +
                  (if hasParams then [paramsForm { paramSpecs:: c.paramSpecs, params:: c.params, initialValues:: c.initialValues, issues:: issues }] else []) +
                  [{
                    element: 'div',
                    attributes: { class: 'buttons' },
                    children:
                      (if hasParams then [planButton] else []) +
                      (if applicable then [applyForm { evaluationId:: c.evaluationId, label:: c.label }] else []),
                  }],
              },
            ],
          },
        params:
          local controlsLib =
            local text(value) = if value == null then null else std.toString(value);

            local option = {
              local c = self,
              value:: error 'option requires a value',
              selected:: false,
              html: {
                element: 'option',
                attributes: { value: c.value, selected: c.selected },
                children: [c.value],
              },
            };

            local numberControl = {
              local c = self,
              name:: error 'numberControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
              },
            };

            local textControl = {
              local c = self,
              name:: error 'textControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'text', name: c.name, value: c.value },
              },
            };

            local selectControl = {
              local c = self,
              name:: error 'selectControl requires a name',
              options:: error 'selectControl requires options',
              value:: null,
              local current = if c.value == null then '' else std.toString(c.value),
              html: {
                element: 'select',
                attributes: { name: c.name },
                children: [
                  option { value:: v, selected:: v == current }
                  for v in [''] + c.options
                ],
              },
            };

            local multiSelectControl = {
              local c = self,
              name:: error 'multiSelectControl requires a name',
              options:: error 'multiSelectControl requires options',
              value:: null,
              local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
              html: {
                element: 'select',
                attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                children: [
                  option { value:: v, selected:: std.member(current, v) }
                  for v in c.options
                ],
              },
            };

            local repeatedTextControl = {
              local c = self,
              name:: error 'repeatedTextControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
              ],
            };

            local hiddenControl = {
              local c = self,
              name:: error 'hiddenControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
              ],
            };

            local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

            local itemSpec(spec) =
              local items = std.get(spec, 'items', 'string');
              if std.isObject(items) then items else { type: items };

            local scalarTypes = ['number', 'string', 'boolean'];

            local scalarControl = {
              local c = self,
              spec:: error 'scalarControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(c.spec),
              html:
                if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                else (textControl { name:: c.name, value:: c.value }).html,
            };

            local arrayControl = {
              local c = self,
              spec:: error 'arrayControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(itemSpec(c.spec)),
              html:
                if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                else (repeatedTextControl { name:: c.name, value:: c.value }).html,
            };

            {
              scalarTypes: scalarTypes,
              scalarControl: scalarControl,
              arrayControl: arrayControl,
              hiddenControl: hiddenControl,
            };

          local style = |||
            @scope (.table-params) {
              :scope.card {
                padding: 0.25em;
              }
              :scope {
                font-family: monospace;
              }
              summary {
                cursor: pointer;
                color: var(--primary-color);
                padding: 0.3em 0.4em;
                user-select: none;
              }
              form {
                display: flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.75em;
                margin: 0;
                padding: 0.3em 0.4em 0.6em;
              }
              .group {
                display: flex;
                flex-direction: column;
                gap: 0.3em;
              }
              .group-title {
                opacity: 0.6;
              }
              .fields {
                display: flex;
                flex-wrap: wrap;
                align-items: flex-end;
                gap: 0.5em 1em;
              }
              label {
                display: flex;
                flex-direction: column;
                gap: 0.2em;
              }
              .values {
                display: flex;
                flex-direction: column;
                gap: 0.2em;
              }
              input, select {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 0.6em;
              }
              input:focus, select:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .buttons {
                display: flex;
                align-items: center;
                gap: 0.75em;
              }
              button {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 1em;
                cursor: pointer;
              }
              button:hover, button:focus {
                color: var(--primary-color);
                border-color: var(--primary-color);
              }
              a {
                color: var(--primary-color);
              }
            }
          |||;

          local isSet(value) = value != null && value != '' && value != [];

          local roleOf(spec) = std.get(spec, 'role', null);

          local field = {
            local c = self,
            spec:: error 'field requires a spec',
            value:: null,
            html: {
              element: 'label',
              children: [
                { element: 'span', children: [c.spec.name] },
                if c.spec.type == 'array' then {
                  element: 'div',
                  attributes: { class: 'values' },
                  children: [controlsLib.arrayControl { spec:: c.spec, value:: c.value }],
                }
                else controlsLib.scalarControl { spec:: c.spec, value:: c.value },
              ],
            },
          };

          local group = {
            local c = self,
            title:: error 'group requires a title',
            specs:: error 'group requires specs',
            params:: {},
            html: {
              element: 'div',
              attributes: { class: 'group' },
              children: [
                { element: 'span', attributes: { class: 'group-title' }, children: [c.title] },
                {
                  element: 'div',
                  attributes: { class: 'fields' },
                  children: [field { spec:: spec, value:: std.get(c.params, spec.name, null) } for spec in c.specs],
                },
              ],
            },
          };

          local clearLink = {
            local c = self,
            href:: error 'clearLink requires an href',
            html: { element: 'a', attributes: { href: c.href }, children: ['Clear'] },
          };

          {
            local c = self,
            paramSpecs:: [],
            params:: {},
            clearHref:: null,
            open:: true,
            local filterSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'filter'],
            local sortSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'sort'],
            local keptSpecs = [spec for spec in c.paramSpecs if !std.member(['filter', 'sort', 'pagination'], roleOf(spec))],
            local active = std.length([spec for spec in filterSpecs + sortSpecs if isSet(std.get(c.params, spec.name, null))]),
            local hasFilters = std.length(filterSpecs) > 0,
            local hasSort = std.length(sortSpecs) > 0,
            local title = if hasFilters && hasSort then 'Filter & sort' else if hasFilters then 'Filter' else 'Sort',
            visible:: hasFilters || hasSort,
            html: [
              { element: 'style', children: [style] },
              {
                element: 'details',
                attributes: { class: 'card table-params', open: c.open || active > 0 },
                children: [
                  { element: 'summary', children: [title + (if active > 0 then ' (%d)' % active else '')] },
                  {
                    element: 'form',
                    attributes: { method: 'get' },
                    children:
                      (if hasFilters then [group { title:: 'Filter', specs:: filterSpecs, params:: c.params }] else []) +
                      (if hasSort then [group { title:: 'Sort', specs:: sortSpecs, params:: c.params }] else []) +
                      [controlsLib.hiddenControl { name:: spec.name, value:: std.get(c.params, spec.name, null) } for spec in keptSpecs] +
                      [{
                        element: 'div',
                        attributes: { class: 'buttons' },
                        children:
                          [{ element: 'button', attributes: { type: 'submit' }, children: ['Apply'] }] +
                          (if active > 0 && c.clearHref != null then [clearLink { href:: c.clearHref }] else []),
                      }],
                  },
                ],
              },
            ],
          },
      };
      local html = {
        manifestHtml(tree): std.native('invoke:html')('manifestHtml', [tree]),
      };

      local isNode(value) =
        std.type(value) == 'object' && std.objectHas(value, '_node') && std.objectHasAll(value, '_queryPath');

      local collectNeighbors(obj, textPrefix='', exclude=[], linkStrings=false, parent=[]) =
        std.flatMap(
          function(k)
            if std.member(exclude, k) || std.substr(k, 0, 1) == '_' then []
            else
              local value = obj[k];
              local textPath = if textPrefix == '' then k else '%s/%s' % [textPrefix, k];
              if isNode(value) then [{ link: value._queryPath, text: textPath, name:: k, parent:: parent }]
              else if std.type(value) == 'object' then collectNeighbors(value, textPath, exclude, linkStrings, parent + [k])
              else if linkStrings && std.type(value) == 'string' then [{ link: value, text: textPath, external: true, name:: k, parent:: parent }]
              else [],
          std.objectFields(obj)
        );

      local linksItems(obj) =
        local links = std.get(obj, 'links', {});
        if std.type(links) != 'object' then []
        else std.flatMap(
          function(k)
            local value = links[k];
            if isNode(value) then [{ link: value._queryPath, text: k }]
            else if std.type(value) == 'string' then [{ link: value, text: k, external: true }]
            else [],
          std.objectFields(links)
        );

      local filterItems(obj, title, items) =
        local hidden = std.get(std.get(std.get(obj, 'list', {}), 'hiddenItems', {}), title, []);
        [item for item in items if !std.member(hidden, item.text)];

      local groupByParent(prefix, items) =
        if std.all([std.length(item.parent) == 0 for item in items]) then [{ title: prefix, items: items }]
        else
          local titleOf(item) = std.join('/', [prefix] + item.parent);
          [
            { title: title, items: [item { text: item.name } for item in items if titleOf(item) == title] }
            for title in std.set([titleOf(item) for item in items])
          ];

      local linksGroups(obj) =
        local links = std.get(obj, 'links', {});
        if std.type(links) != 'object' then []
        else std.flatMap(
          function(k)
            local value = links[k];
            if std.type(value) == 'object' && !isNode(value) then [
              group
              for parent in groupByParent(k, collectNeighbors(value, linkStrings=true))
              for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
            ]
            else [],
          std.objectFields(links)
        );

      local curatedLinks(obj) =
        std.set([
          item.link
          for item in linksItems(obj) + std.flatMap(function(group) group.items, linksGroups(obj))
        ]);

      local neighborKeys(obj) = [
        k
        for k in std.objectFields(obj)
        if !std.member(['data', '_view', 'links'], k) && std.substr(k, 0, 1) != '_' && std.type(obj[k]) == 'object'
      ];

      local nodeGroupsSpec(obj) = std.get(std.get(obj, 'list', {}), 'nodeGroups', {});

      local nodeGroupedKeys(obj) =
        local spec = nodeGroupsSpec(obj);
        std.set(std.flattenArrays([spec[title] for title in std.objectFields(spec)]));

      local neighborItems(obj) =
        local curated = curatedLinks(obj);
        local grouped = nodeGroupedKeys(obj);
        filterItems(obj, '', [
          { link: obj[k]._queryPath, text: k }
          for k in neighborKeys(obj)
          if isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated) && !std.setMember(k, grouped)
        ] + linksItems(obj));

      local nodeGroups(obj) =
        local spec = nodeGroupsSpec(obj);
        local curated = curatedLinks(obj);
        [
          group
          for title in std.objectFields(spec)
          for group in [{
            title: title,
            items: filterItems(obj, title, [
              { link: obj[k]._queryPath, text: k }
              for k in spec[title]
              if std.objectHas(obj, k) && isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated)
            ]),
          }]
          if std.length(group.items) > 0
        ];

      local childGroups(obj) =
        local curated = curatedLinks(obj);
        [
          group
          for k in neighborKeys(obj)
          if !isNode(obj[k])
          for parent in groupByParent(k, [item for item in collectNeighbors(obj[k]) if !std.setMember(item.link, curated)])
          for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
          if std.length(group.items) > 0
        ];

      local orderGroups(groups, order) =
        local rank = { [order[i]]: i for i in std.range(0, std.length(order) - 1) };
        local keyed = [
          { group: groups[i], key: std.get(rank, groups[i].title, std.length(order) + i) }
          for i in std.range(0, std.length(groups) - 1)
        ];
        [entry.group for entry in std.sort(keyed, function(entry) entry.key)];

      local neighborGroups(obj) =
        local list = std.get(obj, 'list', {});
        local hidden = std.get(list, 'hiddenGroups', []);
        [
          group
          for group in orderGroups(linksGroups(obj) + childGroups(obj) + nodeGroups(obj), std.get(list, 'groupOrder', []))
          if !std.member(hidden, group.title)
        ];

      local safeGet(obj, path) =
        std.foldl(
          function(acc, k)
            if acc != null && std.isObject(acc) && std.objectHasAll(acc, k) then acc[k] else null,
          path,
          obj
        );

      local baseView = {
        local n = self,
        _view:: {
          fragment: error 'view requires a fragment',
          page: c.page {
            fragment:: n._view.fragment,
            breadcrumbs:: c.breadcrumbs { pathTemplate:: std.get($, '_pathTemplate', []), node:: $ },
          },
          html: html.manifestHtml(self.page),
        },
      };

      local listView = baseView {
        _view+:: {
          fragment: c.list {
            items:: neighborItems($),
            groups:: neighborGroups($),
            columns:: std.get(std.get($, 'list', {}), 'columns', 1),
          },
        },
      };

      local yamlView = baseView {
        _view+:: {
          fragment: c.yaml { data:: $.data },
        },
      };

      local columnValue(item, col) =
        if std.objectHasAll(col, 'value') then col.value(item) else safeGet(item, col.path);

      local isAlphanumeric(ch) =
        (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9');

      local labelWords(label) = [
        word
        for word in std.split(std.join('', [if isAlphanumeric(ch) then ch else ' ' for ch in std.stringChars(label)]), ' ')
        if word != ''
      ];

      local lowerCamelCase(label) =
        local parts = labelWords(std.toString(label));
        if std.length(parts) == 0 then ''
        else std.asciiLower(parts[0]) + std.join('', [std.asciiUpper(part[0]) + part[1:] for part in parts[1:]]);

      local columnKey(col) = std.get(col, 'key', lowerCamelCase(col.label));

      local projectItem(item, columns) = {
        [col.key]: value
        for col in columns
        for value in [columnValue(item, col)]
        if value != null
      };

      local tableView = baseView {
        data:: error 'table requires data',
        local table = std.get($, 'table', {}),
        local at = std.get(table, 'at', ['items']),
        local columns = [col { key: columnKey(col) } for col in std.get(table, 'columns', [])],
        local found = safeGet($.data, at),
        local dataItems = if std.isArray(found) then found else [],
        items: [projectItem(item, columns) for item in dataItems],
        local specs = std.get($, '_paramSpecs', []),
        local params = std.get($, '_params', {}),
        local droppedNames = [spec.name for spec in specs if std.member(['filter', 'sort', 'pagination'], std.get(spec, 'role', null))],
        local cleared = $ { _params: { [k]: params[k] for k in std.objectFields(params) if !std.member(droppedNames, k) } },
        _view+:: {
          fragment:
            c.table {
              items:: $.items,
              columns:: columns,
              rowLinks:: linkspecs.rowLinksFor($, std.get($, 'linkSpecs', []), at),
              pagination:: std.get(std.get($, 'links', {}), 'pagination', null),
              params:: c.params {
                paramSpecs:: specs,
                params:: params,
                open:: std.get(std.get(table, 'params', {}), 'open', true),
                clearHref:: if std.objectHasAll(cleared, '_queryPath') then cleared._queryPath else null,
              },
            },
        },
      };

      local treeView = baseView {
        _view+:: {
          fragment:
            local tree = std.get($, 'tree', {});
            c.resource {
              items:: neighborItems($),
              groups:: neighborGroups($),
              columns:: std.get(std.get($, 'list', {}), 'columns', 1),
              content:: c.tree {
                nodes:: std.get(tree, 'nodes', []),
                item:: std.get(tree, 'item', super.item),
              },
            },
        },
      };

      local resourceView = baseView {
        _view+:: {
          fragment: c.resource {
            data:: $.data,
            items:: neighborItems($),
            groups:: neighborGroups($),
            columns:: std.get(std.get($, 'list', {}), 'columns', 1),
            stacked:: std.get(std.get($, 'resource', {}), 'stacked', false),
          },
        },
      };

      local actionView = baseView {
        _view+:: {
          fragment: c.action {
            evaluationId:: std.get($, '_evaluationId', ''),
            evaluatedAt:: std.get($, '_evaluatedAt', ''),
            summary:: std.get($, '_summary', ''),
            paramSpecs:: std.get($, '_paramSpecs', []),
            params:: std.get($, '_params', {}),
            initialValues:: std.get($, '_paramInitialValues', {}),
            action:: std.get($, '_action', null),
          },
        },
      };

      local failureView = failure.withFailure {
        _view+:: {
          fragment: if $._failure != null then c.failure { failure:: $._failure } else super.fragment,
        },
      };

      local withNode = {
        view+: failureView,
        node: self.view + linkspecs.withLinkSpecs,
      };

      {
        default: { view: listView } + withNode,
        list: { view: listView, component: c.list } + withNode,
        table: { view: tableView, component: c.table } + withNode,
        tree: { view: treeView, component: c.tree } + withNode,
        yaml: { view: yamlView, component: c.yaml } + withNode,
        resource: { view: resourceView, component: c.resource } + withNode,
        action: { view: actionView, component: c.action } + withNode,
        failure: { view: failureView, component: c.failure },
        page: { component: c.page },
        breadcrumbs: { component: c.breadcrumbs },
      };
    local html = {
      manifestHtml(tree): std.native('invoke:html')('manifestHtml', [tree]),
    };
    local logs =
      local a =
        local failure =
          local isFailure(value) = std.isObject(value) && std.objectHas(value, '_failure');

          {
            isFailure: isFailure,
            withFailure: {
              _failure:: if isFailure(std.get(self, 'response')) then self.response._failure else null,
            },
          };
        local linkspecs =
          local url(u) = std.native('invoke:url')('format', [u]);

          local walk(current, remaining) =
            if std.length(remaining) == 0 then
              if std.type(current) == 'array' then current else [current]
            else
              local next =
                if std.type(current) == 'object' then std.get(current, remaining[0], null)
                else null;
              if next == null then []
              else if std.type(next) == 'array' then
                std.flatMap(function(item) walk(item, remaining[1:]), next)
              else
                walk(next, remaining[1:]);

          local itemPath(item, path) =
            std.foldl(
              function(acc, seg) if std.type(acc) == 'object' then std.get(acc, seg, null) else null,
              path,
              item
            );

          local keyLabels(keySegs, item) = [
            if std.objectHas(seg, 'const') then seg.const else std.toString(itemPath(item, seg.path))
            for seg in keySegs
          ];

          local nestEntries(entries, depth) =
            local nestGroup(group) =
              local ending = [e for e in group if std.length(e.labels) == depth + 1];
              local deeper = [e for e in group if std.length(e.labels) > depth + 1];
              if std.length(deeper) == 0 then ending[std.length(ending) - 1].value
              else if std.length(ending) == 0 then nestEntries(deeper, depth + 1)
              else ending[std.length(ending) - 1].value + nestEntries(deeper, depth + 1);
            local sorted = std.sort(entries, function(e) e.labels[depth]);
            local n = std.length(sorted);
            local starts = [i for i in std.range(0, n - 1) if i == 0 || sorted[i].labels[depth] != sorted[i - 1].labels[depth]];
            local bounds = starts + [n];
            {
              [sorted[bounds[j]].labels[depth]]: nestGroup(sorted[bounds[j]:bounds[j + 1]])
              for j in std.range(0, std.length(starts) - 1)
            };

          local splitPrefix(valueSegs) =
            if std.length(valueSegs) == 0 then { prefix: [], suffix: [] }
            else if std.objectHas(valueSegs[0], 'param') || std.objectHas(valueSegs[0], 'path') then { prefix: [], suffix: valueSegs }
            else
              local rest = splitPrefix(valueSegs[1:]);
              { prefix: [valueSegs[0]] + rest.prefix, suffix: rest.suffix };

          local originValue(node, name) =
            if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else node[name];

          local resolveBase(root, node, prefixSegs) =
            std.foldl(
              function(acc, seg)
                if std.objectHas(seg, 'const') then acc[seg.const]
                else acc[seg.origin](std.toString(originValue(node, seg.origin))),
              prefixSegs,
              root
            );

          local resolveKey(spec, item) =
            if std.type(spec) == 'string' then spec
            else
              local raw = itemPath(item, spec.path);
              if std.objectHas(spec, 'transform') then spec.transform(raw) else raw;

          local resolveFromBase(base, item, suffixSegs) =
            std.foldl(
              function(acc, seg)
                if std.objectHas(seg, 'param') then
                  acc[resolveKey(seg.param, item)](std.toString(itemPath(item, seg.path)))
                else if std.objectHas(seg, 'const') then
                  acc[seg.const]
                else
                  acc[resolveKey(seg, item)],
              suffixSegs,
              base
            );

          local resolvable(item, valueSegs) =
            std.all(
              [itemPath(item, seg.path) != null for seg in valueSegs if std.objectHas(seg, 'path')] +
              [
                itemPath(item, seg.param.path) != null
                for seg in valueSegs
                if std.objectHas(seg, 'param') && std.type(seg.param) == 'object'
              ]
            );

          local resolveLiteralSegment(node, item, seg) =
            if std.objectHas(seg, 'const') then seg.const
            else if std.objectHas(seg, 'origin') then std.toString(originValue(node, seg.origin))
            else resolveKey(seg, item);

          local resolveLiteralSegments(node, item, segs) =
            std.foldl(function(acc, seg) acc + resolveLiteralSegment(node, item, seg), segs, '');

          local resolveUrl(node, item, literal) =
            local query = std.get(literal, 'query', {});
            url({
              scheme: std.get(literal, 'scheme', null),
              host: resolveLiteralSegments(node, item, std.get(literal, 'host', [])),
              path: [resolveLiteralSegment(node, item, seg) for seg in std.get(literal, 'path', [])],
              params: { [k]: resolveLiteralSegments(node, item, query[k]) for k in std.objectFields(query) },
            });

          local urlSegments(literal) =
            std.get(literal, 'host', []) + std.get(literal, 'path', [])
            + std.flattenArrays([literal.query[k] for k in std.objectFields(std.get(literal, 'query', {}))]);

          local specEntries(node, spec, root) =
            if std.type(spec.value) == 'object' then
              local segs = urlSegments(spec.value);
              [
                if resolvable(item, segs)
                then { labels: keyLabels(spec.keys, item), value: resolveUrl(node, item, spec.value) }
                else null
                for item in walk(node.data, spec.at)
              ]
            else
              local split = splitPrefix(spec.value);
              local base = resolveBase(root, node, split.prefix);
              [
                if resolvable(item, spec.value)
                then { labels: keyLabels(spec.keys, item), value: resolveFromBase(base, item, split.suffix) }
                else null
                for item in walk(node.data, spec.at)
              ];

          local linksFromEntries(entriesPerSpec) =
            local entries = [e for entries in entriesPerSpec for e in entries if e != null];
            if std.length(entries) == 0 then {} else nestEntries(entries, 0);

          local buildLinks(node, specs, root=import 'root') =
            linksFromEntries([specEntries(node, spec, root) for spec in specs]);

          local rowLinksFor(node, specs, at) =
            local matches = [i for i in std.range(0, std.length(specs) - 1) if specs[i].at == at];
            if std.length(matches) == 0 then []
            else
              local entries =
                if std.objectHasAll(node, '_linkEntries') then node._linkEntries[matches[0]]
                else specEntries(node, specs[matches[0]], import 'root');
              [if e == null then null else e.value for e in entries];

          {
            buildLinks: buildLinks,
            rowLinksFor: rowLinksFor,
            withLinkSpecs: {
              linkSpecs:: [],
              _linkEntries:: [specEntries(self, spec, import 'root') for spec in self.linkSpecs],
              links: linksFromEntries(self._linkEntries),
            },
          };
        local c = {
          list:
            local style = |||
              @scope (.list) {
                :scope {
                  font-family: monospace;
                  display: inline-flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
                a {
                  color: var(--primary-color);
                  border-radius: 0.5em;
                }
                a:hover {
                  text-decoration: none;
                }
                a:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                ul {
                  list-style: none;
                  margin: 0;
                  padding: 0;
                }
                :scope.columns {
                  flex-direction: row;
                  flex-wrap: wrap;
                  align-items: flex-start;
                }
                .list-column {
                  display: flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
              }
            |||;

            local itemList = {
              local c = self,
              items:: error 'ItemList requires items',
              html: {
                element: 'ul',
                children: [
                  {
                    element: 'li',
                    children: [{
                      element: 'a',
                      attributes: { href: item.link } + (
                        if std.get(item, 'external', false)
                        then { target: '_blank', rel: 'noopener noreferrer' }
                        else {}
                      ),
                      children: [item.text],
                    }],
                  }
                  for item in c.items
                ],
              },
            };

            local card = {
              local c = self,
              title:: null,
              items:: error 'Card requires items',
              lines:: std.length(c.items) + (if c.title == null then 0 else 1),
              html: {
                element: 'nav',
                attributes: { class: 'card' },
                children:
                  (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                  + [itemList { items:: c.items }],
              },
            };

            local column = {
              local c = self,
              cards:: error 'Column requires cards',
              html: {
                element: 'div',
                attributes: { class: 'list-column' },
                children: [card.html for card in c.cards],
              },
            };

            local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

            local distribute(cards, count) =
              local target = lineCount(cards) / count;
              std.foldl(
                function(columns, card)
                  local last = columns[std.length(columns) - 1];
                  if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                  then columns + [[card]]
                  else columns[:std.length(columns) - 1] + [last + [card]],
                cards,
                [[]]
              );

            {
              local c = self,
              items:: error 'List requires items',
              groups:: [],
              columns:: 1,
              style:: '',
              local cards =
                (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
                + [card { title:: group.title, items:: group.items } for group in c.groups],
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'aside',
                  attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                  children:
                    if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                    else [card.html for card in cards],
                },
              ],
            },
          table:
            local style = |||
              @scope (.table-card) {
                :scope.card {
                  padding: 0.25em;
                }
                :scope {
                  display: inline-flex;
                  flex-direction: column;
                  align-items: flex-start;
                  gap: 0.5em;
                }
              }
              @scope (.table) {
                :scope {
                  border-collapse: separate;
                  border-spacing: 0;
                  font-family: monospace;
                }
                th {
                  color: var(--primary-color);
                  font-weight: bold;
                  padding: 0.3em 0.4em;
                  cursor: pointer;
                  user-select: none;
                  white-space: nowrap;
                }
                th:hover {
                  text-decoration: underline;
                }
                th.sort-asc::after {
                  content: ' ↑';
                }
                th.sort-desc::after {
                  content: ' ↓';
                }
                td {
                  padding: 0;
                  border-top: 2px solid transparent;
                  border-bottom: 2px solid transparent;
                }
                td:first-child {
                  border-left: 2px solid transparent;
                }
                td:last-child {
                  border-right: 2px solid transparent;
                }
                td > * {
                  display: block;
                  box-sizing: border-box;
                  height: 100%;
                  padding: 0.3em 0.4em;
                }
                td > a {
                  text-decoration: none;
                  color: var(--on-background-color);
                }
                tbody tr:has(a):hover {
                  background-color: var(--container-low-color);
                }
                tbody tr:has(a:focus) td {
                  background-color: var(--container-low-color);
                  border-color: var(--primary-color);
                }
                tbody tr:has(a:focus) td:first-child {
                  border-radius: 0.8em 0 0 0.8em;
                }
                tbody tr:has(a:focus) td:last-child {
                  border-radius: 0 0.8em 0.8em 0;
                }
                td > a:focus {
                  outline: none;
                }
                td.empty {
                  text-align: center;
                  opacity: 0.6;
                }
              }
              @scope (.table-pagination) {
                :scope {
                  display: flex;
                  align-items: stretch;
                  width: fit-content;
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  overflow: hidden;
                  background: var(--container-low-color);
                  font-family: monospace;
                }
                a, span.disabled {
                  display: flex;
                  align-items: center;
                  justify-content: center;
                  line-height: 1;
                  width: 2.6rem;
                  height: 2.6rem;
                  font-size: 1.4em;
                  border-right: 1px solid var(--border-color);
                  text-decoration: none;
                  color: var(--on-background-color);
                }
                a:last-child, span.disabled:last-child {
                  border-right: none;
                }
                a:hover {
                  background-color: var(--background-color);
                }
                span.disabled {
                  opacity: 0.4;
                }
              }
            |||;

            local sortScript = |||
              (function () {
                if (window.__tableSortBound) return;
                window.__tableSortBound = true;

                var observer = null;

                function headers(table) {
                  return Array.prototype.slice.call(table.querySelectorAll('thead th'));
                }

                function cellText(row, i) {
                  var td = row.children[i];
                  return td ? td.textContent.trim() : '';
                }

                function compare(a, b) {
                  var na = Number(a);
                  var nb = Number(b);
                  if (a !== '' && b !== '' && !isNaN(na) && !isNaN(nb)) return na - nb;
                  return a.localeCompare(b);
                }

                function apply(table) {
                  var ths = headers(table);
                  ths.forEach(function (th) { th.classList.remove('sort-asc', 'sort-desc'); });
                  var tbody = table.querySelector('tbody');
                  if (!tbody || tbody.querySelector('td.empty')) return;
                  var rows = Array.prototype.slice.call(tbody.querySelectorAll('tr'));
                  rows.forEach(function (r, idx) { if (r.dataset.order === undefined) r.dataset.order = String(idx); });
                  var key = window.hashParams.get('sort');
                  var desc = window.hashParams.get('dir') === 'desc';
                  var i = -1;
                  ths.forEach(function (th, idx) { if (th.dataset.col === key) i = idx; });
                  if (i >= 0) ths[i].classList.add(desc ? 'sort-desc' : 'sort-asc');
                  rows.sort(function (a, b) {
                    if (i < 0) return Number(a.dataset.order) - Number(b.dataset.order);
                    var r = compare(cellText(a, i), cellText(b, i));
                    return desc ? -r : r;
                  });
                  rows.forEach(function (r) { tbody.appendChild(r); });
                }

                function applyAll() {
                  if (observer) observer.disconnect();
                  document.querySelectorAll('table.table').forEach(apply);
                  if (observer) {
                    var target = document.getElementById('node') || document.body;
                    if (target) observer.observe(target, { childList: true, subtree: true });
                  }
                }

                document.addEventListener('click', function (e) {
                  var th = e.target.closest ? e.target.closest('th') : null;
                  if (!th || !th.dataset.col) return;
                  var table = th.closest('table.table');
                  if (!table) return;
                  var key = th.dataset.col;
                  var curKey = window.hashParams.get('sort');
                  var curDesc = window.hashParams.get('dir') === 'desc';
                  if (curKey !== key) {
                    window.hashParams.set('sort', key);
                    window.hashParams.remove('dir');
                  } else if (!curDesc) {
                    window.hashParams.set('dir', 'desc');
                  } else {
                    window.hashParams.remove('sort');
                    window.hashParams.remove('dir');
                  }
                  applyAll();
                });

                function init() {
                  observer = new MutationObserver(applyAll);
                  applyAll();
                }

                if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
                else init();
              })();
            |||;

            local slug(label) = std.asciiLower(std.strReplace(std.toString(label), ' ', '-'));

            local cellText(item, col) =
              local val = std.get(item, col.key, null);
              if val == null then '' else std.toString(val);

            local rowHref(target) =
              if std.type(target) == 'object' && std.objectHasAll(target, '_queryPath')
              then target._queryPath
              else null;

            local cell = {
              local c = self,
              item:: error 'Cell requires item',
              col:: error 'Cell requires col',
              href:: null,
              first:: true,
              local text = cellText(c.item, c.col),
              html:
                if c.href == null then
                  { element: 'span', children: [text] }
                else
                  { element: 'a', attributes: { href: c.href } + (if c.first then {} else { tabindex: '-1' }), children: [text] },
            };

            local emptyRow = {
              local c = self,
              columnCount:: error 'EmptyRow requires columnCount',
              html: {
                element: 'tr',
                children: [{
                  element: 'td',
                  attributes: { class: 'empty', colspan: std.max(1, c.columnCount) },
                  children: [{ element: 'span', children: ['No items'] }],
                }],
              },
            };

            local navLink = {
              local c = self,
              icon:: error 'NavLink requires icon',
              title:: error 'NavLink requires title',
              href:: null,
              html:
                if c.href == null then
                  { element: 'span', attributes: { class: 'disabled', title: c.title }, children: [c.icon] }
                else
                  { element: 'a', attributes: { href: c.href, title: c.title }, children: [c.icon] },
            };

            local paginationDirections = [
              { key: 'first', icon: '«', title: 'First page' },
              { key: 'prev', icon: '‹', title: 'Previous page' },
              { key: 'next', icon: '›', title: 'Next page' },
              { key: 'last', icon: '»', title: 'Last page' },
            ];

            local paginationNav = {
              local c = self,
              pagination:: null,
              local links = if c.pagination == null then {} else c.pagination,
              visible:: std.length(std.objectFields(links)) > 0,
              html: {
                element: 'div',
                attributes: { class: 'table-pagination' },
                children: [
                  local target = std.get(links, dir.key, null);
                  (navLink {
                     icon:: dir.icon,
                     title:: dir.title,
                     href:: if target == null then null else target._queryPath,
                   }).html
                  for dir in paginationDirections
                ],
              },
            };

            {
              local c = self,
              items:: error 'Table requires items',
              columns:: [],
              rowLinks:: [],
              pagination:: null,
              params:: null,
              local rows = if std.isArray(c.items) then c.items else [],
              local nav = paginationNav { pagination:: c.pagination },
              html: [
                { element: 'style', children: [style] },
              ] + (if c.params != null && c.params.visible then [c.params] else []) + [
                {
                  element: 'div',
                  attributes: { class: 'card table-card' },
                  children: [
                    {
                      element: 'table',
                      attributes: { class: 'table' },
                      children: [
                        {
                          element: 'thead',
                          children: [{
                            element: 'tr',
                            children: [
                              { element: 'th', attributes: { 'data-col': slug(col.label) }, children: [col.label] }
                              for col in c.columns
                            ],
                          }],
                        },
                        {
                          element: 'tbody',
                          children:
                            if std.length(rows) == 0 then [emptyRow { columnCount:: std.length(c.columns) }]
                            else [
                              local item = rows[r];
                              local href = rowHref(if r < std.length(c.rowLinks) then c.rowLinks[r] else null);
                              {
                                element: 'tr',
                                children: [
                                  { element: 'td', children: [cell { item:: item, col:: c.columns[i], href:: href, first:: i == 0 }] }
                                  for i in std.range(0, std.length(c.columns) - 1)
                                ],
                              }
                              for r in std.range(0, std.length(rows) - 1)
                            ],
                        },
                      ],
                    },
                  ] + (if nav.visible then [nav.html] else []),
                },
                { element: 'script', children: [{ html: sortScript }] },
              ],
            },
          tree:
            local style = |||
              @scope (.tree) {
                :scope {
                  font-family: monospace;
                  display: block;
                  overflow-x: auto;
                  line-height: 1.3;
                }
                ul {
                  list-style: none;
                  margin: 0;
                  padding: 0;
                }
                li {
                  white-space: pre;
                }
                a {
                  color: var(--primary-color);
                }
                a:hover {
                  text-decoration: none;
                }
                .prefix {
                  opacity: 0.4;
                  user-select: none;
                }
                .detail {
                  opacity: 0.55;
                  margin-left: 0.75em;
                  font-size: 0.85em;
                }
              }
            |||;

            local link = {
              local c = self,
              node:: error 'Link requires a node',
              html: {
                element: 'a',
                attributes: { href: c.node.link },
                children: [c.node.text],
              },
            };

            local rowsOf(nodes, indent, root) = std.flatMap(
              function(i)
                local node = nodes[i];
                local last = i == std.length(nodes) - 1;
                [{
                  node: node,
                  prefix: if root then '' else indent + (if last then '╰─ ' else '├─ '),
                }] + rowsOf(
                  std.get(node, 'children', []),
                  if root then '' else indent + (if last then '   ' else '│  '),
                  false,
                ),
              std.range(0, std.length(nodes) - 1)
            );

            local row = {
              local c = self,
              prefix:: error 'Row requires a prefix',
              item:: error 'Row requires an item',
              html: {
                element: 'li',
                children: [
                  { element: 'span', attributes: { class: 'prefix' }, children: [c.prefix] },
                  c.item,
                ],
              },
            };

            local rowList = {
              local c = self,
              rows:: error 'RowList requires rows',
              item:: error 'RowList requires an item',
              html: {
                element: 'ul',
                children: [
                  row { prefix:: r.prefix, item:: c.item { node:: r.node } }
                  for r in c.rows
                ],
              },
            };

            {
              local c = self,
              nodes:: error 'Tree requires nodes',
              item:: link,
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'section',
                  attributes: { class: 'tree card' },
                  children: [rowList { rows:: rowsOf(c.nodes, '', true), item:: c.item }],
                },
              ],
            },
          yaml:
            local yaml = {
              local c = self,

              indent(depth)::
                std.join('', std.makeArray(depth * 2, function(_) ' ')),

              scalar(v)::
                if std.type(v) == 'null' then 'null'
                else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
                else if std.type(v) == 'object' then '{}'
                else if std.type(v) == 'array' then '[]'
                else '%s' % v,

              at(links, k)::
                if std.isObject(links) && std.isString(k) then std.get(links, k, null)
                else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
                else null,

              href(target)::
                if std.isString(target) then target
                else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
                else null,

              link(target, children, style)::
                local href = c.href(target);
                if href == null then { element: 'span', attributes: { style: style }, children: children }
                else { element: 'a', attributes: { href: href, style: style }, children: children },

              key(k, target)::
                c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

              value(v, target)::
                if c.href(target) == null then c.scalar(v)
                else c.link(target, [c.scalar(v)], 'color: inherit'),

              isMultiline(v)::
                std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

              leaf:: {
                local l = self,
                prefix:: [],
                data:: error 'leaf requires data',
                target:: null,
                depth:: 0,
                html:
                  if !c.isMultiline(l.data) then
                    [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                  else
                    local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                    local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                    local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                    [{ element: 'div', children: l.prefix + [indicator] }] + [
                      { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                      for line in lines
                    ],
              },

              isLeaf(value)::
                !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

              mapLeaves(value, fn, path=[])::
                if c.isLeaf(value) then fn(path, value)
                else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
                else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

              row(key, value, links, depth, bullet)::
                if !c.isLeaf(value) then
                  [{ element: 'div', children: [
                    c.indent(depth),
                    bullet,
                    c.key(key, null),
                    ':',
                  ] }] + c.children(value, links, depth + 1)
                else
                  (c.leaf {
                     prefix:: [
                       c.indent(depth),
                       bullet,
                       c.key(key, c.at(links, 'key')),
                       ': ',
                     ],
                     data:: value,
                     target:: c.at(links, 'value'),
                     depth:: depth,
                   }).html,

              children(value, links, depth)::
                if std.type(value) == 'object' then
                  std.flatMap(
                    function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                    std.objectKeysValues(value)
                  )
                else
                  std.flatMap(
                    function(i)
                      local item = value[i];
                      local itemLinks = c.at(links, i);
                      if std.type(item) == 'object' then
                        local kvs = std.objectKeysValues(item);
                        c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                        std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                      else
                        (c.leaf {
                           prefix:: [c.indent(depth), '- '],
                           data:: item,
                           target:: c.at(itemLinks, 'value'),
                           depth:: depth,
                         }).html,
                    std.range(0, std.length(value) - 1)
                  ),
            };

            local style = |||
              .yaml {
                white-space: pre-wrap;
                word-break: break-all;
              }
              .yaml a {
                text-decoration: none;
              }
              .yaml a:hover {
                text-decoration: underline;
              }
            |||;

            {
              local c = self,
              data:: error 'Yaml requires data',
              embeddedLinks:: null,
              mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
              html: [
                { element: 'style', children: [style] },
                { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
              ],
            },
          page:
            local pageStyle = |||
              * {
                margin: 0;
                padding: 0;
              }
              :root {
                color-scheme: light dark;
                --primary-color: light-dark(#0451a5, #569cd6);
                --error-color: light-dark(#c62828, #f48771);
                --on-background-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 12%, black),
                  color-mix(in srgb, var(--primary-color) 12%, white)
                );
                --background-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 3%, white),
                  color-mix(in srgb, var(--primary-color) 8%, black)
                );
                --container-low-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 8%, white),
                  color-mix(in srgb, var(--primary-color) 15%, black)
                );
                --border-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 20%, white),
                  color-mix(in srgb, var(--primary-color) 30%, black)
                );
              }
              body {
                background-color: var(--background-color);
                color: var(--on-background-color);
                padding: 0.5em;
              }
              .card {
                display: inline-block;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.75em;
              }
              .deck {
                display: contents;
              }
              .deck:has(.breadcrumbs),
              .deck:has(.card ~ .card),
              .deck:has(.list):has(.yaml) {
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.25em;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.25em;
              }
            |||;

            local hashScript = |||
              (function () {
                if (window.hashParams) return;

                function read() {
                  return new URLSearchParams(window.location.hash.slice(1));
                }

                function serialize(p) {
                  var parts = [];
                  p.forEach(function (value, key) {
                    parts.push(value === '' ? encodeURIComponent(key) : encodeURIComponent(key) + '=' + encodeURIComponent(value));
                  });
                  return parts.join('&');
                }

                function write(p) {
                  var s = serialize(p);
                  var base = window.location.pathname + window.location.search;
                  history.replaceState(null, '', s ? base + '#' + s : base);
                }

                window.hashParams = {
                  get: function (key) {
                    return read().get(key);
                  },
                  has: function (key) {
                    return read().has(key);
                  },
                  set: function (key, value) {
                    var p = read();
                    if (value === null || value === undefined) p.delete(key);
                    else p.set(key, value);
                    write(p);
                  },
                  remove: function (key) {
                    this.set(key, null);
                  },
                };
              })();
            |||;
            local navScript = |||
              (function () {
                if (typeof HTMLElement === 'undefined') return;

                var GROUPS = [
                  { key: 'breadcrumbs', title: 'breadcrumbs' },
                  { key: 'links', title: 'links' },
                  { key: 'table', title: 'table' },
                ];

                function scrapeItems() {
                  var items = [];
                  document.querySelectorAll('.breadcrumbs a[href]').forEach(function (a) {
                    var text = a.textContent.trim();
                    if (text) items.push({ text: text, link: a.href, group: 'breadcrumbs' });
                  });
                  document.querySelectorAll('.list a[href]').forEach(function (a) {
                    var text = a.textContent.trim();
                    if (text) items.push({ text: text, link: a.href, group: 'links' });
                  });
                  document.querySelectorAll('.table tbody tr').forEach(function (tr) {
                    var a = tr.querySelector('a[href]');
                    if (!a) return;
                    var text = Array.prototype.map
                      .call(tr.querySelectorAll('td'), function (td) { return td.textContent.trim(); })
                      .filter(Boolean)
                      .join('  ');
                    if (text) items.push({ text: text, link: a.href, group: 'table' });
                  });
                  return items;
                }

                function isBoundary(ch) {
                  return ch === undefined || /[\s_\/\-.]/.test(ch);
                }

                function fuzzyScore(query, text) {
                  if (!query) return 0;
                  var q = query.toLowerCase();
                  var t = text.toLowerCase();
                  var score = 0;
                  var qi = 0;
                  var prev = -2;
                  for (var ti = 0; ti < t.length && qi < q.length; ti++) {
                    if (t[ti] === q[qi]) {
                      score += ti === prev + 1 ? 3 : 1;
                      if (isBoundary(t[ti - 1])) score += 2;
                      prev = ti;
                      qi++;
                    }
                  }
                  return qi === q.length ? score : -1;
                }

                function rank(query, items) {
                  if (!query) return items.slice();
                  var scored = [];
                  for (var i = 0; i < items.length; i++) {
                    var s = fuzzyScore(query, items[i].text);
                    if (s >= 0) scored.push({ item: items[i], score: s, index: i });
                  }
                  scored.sort(function (a, b) { return b.score - a.score || a.index - b.index; });
                  return scored.map(function (e) { return e.item; });
                }

                var template = `
                  <style>
                    :host { font-family: monospace; }
                    dialog {
                      border: 1px solid var(--border-color);
                      border-radius: 0.5em;
                      background: var(--background-color);
                      color: var(--on-background-color);
                      padding: 0;
                      width: min(90vw, 42em);
                      margin-top: 12vh;
                      box-shadow: 0 0.5em 2em rgba(0, 0, 0, 0.35);
                    }
                    dialog::backdrop { background: rgba(0, 0, 0, 0.4); }
                    input {
                      width: 100%;
                      box-sizing: border-box;
                      font: inherit;
                      padding: 0.6em 0.75em;
                      border: none;
                      border-bottom: 1px solid var(--border-color);
                      background: transparent;
                      color: inherit;
                      outline: none;
                    }
                    ul { list-style: none; margin: 0; padding: 0.25em; max-height: 50vh; overflow-y: auto; }
                    li {
                      padding: 0.35em 0.5em;
                      border-radius: 0.25em;
                      cursor: pointer;
                      white-space: nowrap;
                      overflow: hidden;
                      text-overflow: ellipsis;
                    }
                    li.selected { background: var(--container-low-color); }
                    li.empty { opacity: 0.6; cursor: default; }
                    li.group {
                      cursor: default;
                      padding: 0.5em 0.5em 0.15em;
                      opacity: 0.5;
                      font-size: 0.85em;
                      text-transform: uppercase;
                      letter-spacing: 0.05em;
                    }
                    li.group:first-child { padding-top: 0.15em; }
                  </style>
                  <dialog part="modal">
                    <input type="text" autocomplete="off" spellcheck="false" placeholder="Jump to…" />
                    <ul></ul>
                  </dialog>
                `;

                class QuickNav extends HTMLElement {
                  connectedCallback() {
                    if (!this.shadowRoot) this.attachShadow({ mode: 'open' });
                    this.shadowRoot.innerHTML = template;
                    this.modal = this.shadowRoot.querySelector('dialog');
                    this.input = this.shadowRoot.querySelector('input');
                    this.results = this.shadowRoot.querySelector('ul');
                    this.items = [];
                    this.matches = [];
                    this.itemEls = [];
                    this.selected = 0;

                    this.input.addEventListener('input', function () {
                      this.selected = 0;
                      this.render();
                    }.bind(this));

                    this.modal.addEventListener('keydown', this.onKeydown.bind(this));
                    this.modal.addEventListener('click', function (e) {
                      if (e.target === this.modal) this.closeModal();
                    }.bind(this));
                    this.modal.addEventListener('close', function () {
                      window.hashParams.remove('quick-nav');
                    });

                    if (!window.__quickNavBound) {
                      window.__quickNavBound = true;
                      document.addEventListener('keydown', function (e) {
                        if (e.key !== '/' || e.metaKey || e.ctrlKey || e.altKey) return;
                        var el = document.activeElement;
                        while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
                        var tag = el && el.tagName;
                        if (tag === 'INPUT' || tag === 'TEXTAREA' || (el && el.isContentEditable)) return;
                        var nav = document.querySelector('quick-nav');
                        if (nav && !nav.isOpen()) {
                          e.preventDefault();
                          nav.openModal();
                        }
                      }, true);
                    }

                    if (window.hashParams.has('quick-nav')) {
                      requestAnimationFrame(function () { this.openModal(); }.bind(this));
                    }
                  }

                  isOpen() {
                    return !!(this.modal && this.modal.open);
                  }

                  openModal() {
                    this.items = scrapeItems();
                    this.input.value = '';
                    this.selected = 0;
                    this.render();
                    this.modal.showModal();
                    this.input.focus();
                    window.hashParams.set('quick-nav', '');
                  }

                  closeModal() {
                    if (this.modal.open) this.modal.close();
                  }

                  onKeydown(e) {
                    if (e.key === 'ArrowDown') {
                      e.preventDefault();
                      this.move(1);
                    } else if (e.key === 'ArrowUp') {
                      e.preventDefault();
                      this.move(-1);
                    } else if (e.key === 'Enter') {
                      e.preventDefault();
                      this.choose(e.shiftKey);
                    }
                  }

                  move(delta) {
                    if (this.matches.length === 0) return;
                    this.selected = (this.selected + delta + this.matches.length) % this.matches.length;
                    this.highlight();
                  }

                  choose(keepOpen) {
                    var match = this.matches[this.selected];
                    if (!match) return;
                    window.hashParams.remove('quick-nav');
                    var url = new URL(match.link, window.location.href);
                    url.hash = keepOpen ? 'quick-nav' : '';
                    window.location.href = url.toString();
                  }

                  highlight() {
                    for (var i = 0; i < this.itemEls.length; i++) {
                      var on = i === this.selected;
                      this.itemEls[i].classList.toggle('selected', on);
                      if (on) this.itemEls[i].scrollIntoView({ block: 'nearest' });
                    }
                  }

                  render() {
                    var self = this;
                    var ranked = rank(this.input.value.trim(), this.items);
                    this.results.innerHTML = '';
                    this.matches = [];
                    this.itemEls = [];

                    GROUPS.forEach(function (group) {
                      var groupItems = ranked.filter(function (m) { return m.group === group.key; });
                      if (groupItems.length === 0) return;
                      var header = document.createElement('li');
                      header.className = 'group';
                      header.textContent = group.title;
                      self.results.appendChild(header);
                      groupItems.forEach(function (match) {
                        var index = self.matches.length;
                        self.matches.push(match);
                        var li = document.createElement('li');
                        li.textContent = match.text;
                        if (index === self.selected) li.classList.add('selected');
                        li.addEventListener('mousemove', function () {
                          self.selected = index;
                          self.highlight();
                        });
                        li.addEventListener('click', function () {
                          self.selected = index;
                          self.choose();
                        });
                        self.results.appendChild(li);
                        self.itemEls.push(li);
                      });
                    });

                    if (this.matches.length === 0) {
                      var empty = document.createElement('li');
                      empty.className = 'empty';
                      empty.textContent = 'No matches';
                      this.results.appendChild(empty);
                    }
                  }
                }

                if (!customElements.get('quick-nav')) customElements.define('quick-nav', QuickNav);
              })();
            |||;

            {
              local c = self,
              fragment:: error 'HtmlPage requires a fragment',
              breadcrumbs:: { html: [] },
              html: [
                { doctype: 'html' },
                {
                  element: 'html',
                  children: [
                    {
                      element: 'head',
                      children: [
                        { element: 'style', children: [pageStyle] },
                        { element: 'script', children: [{ html: hashScript }] },
                      ],
                    },
                    {
                      element: 'body',
                      children: [
                        { element: 'div', attributes: { class: 'deck' }, children: [c.breadcrumbs, c.fragment] },
                        { element: 'quick-nav' },
                        { element: 'script', children: [{ html: navScript }] },
                      ],
                    },
                  ],
                },
              ],
            },
          resource:
            local list =
              local style = |||
                @scope (.list) {
                  :scope {
                    font-family: monospace;
                    display: inline-flex;
                    flex-direction: column;
                    gap: 0.25em;
                  }
                  a {
                    color: var(--primary-color);
                    border-radius: 0.5em;
                  }
                  a:hover {
                    text-decoration: none;
                  }
                  a:focus {
                    outline: 2px solid var(--primary-color);
                    outline-offset: 2px;
                  }
                  ul {
                    list-style: none;
                    margin: 0;
                    padding: 0;
                  }
                  :scope.columns {
                    flex-direction: row;
                    flex-wrap: wrap;
                    align-items: flex-start;
                  }
                  .list-column {
                    display: flex;
                    flex-direction: column;
                    gap: 0.25em;
                  }
                }
              |||;

              local itemList = {
                local c = self,
                items:: error 'ItemList requires items',
                html: {
                  element: 'ul',
                  children: [
                    {
                      element: 'li',
                      children: [{
                        element: 'a',
                        attributes: { href: item.link } + (
                          if std.get(item, 'external', false)
                          then { target: '_blank', rel: 'noopener noreferrer' }
                          else {}
                        ),
                        children: [item.text],
                      }],
                    }
                    for item in c.items
                  ],
                },
              };

              local card = {
                local c = self,
                title:: null,
                items:: error 'Card requires items',
                lines:: std.length(c.items) + (if c.title == null then 0 else 1),
                html: {
                  element: 'nav',
                  attributes: { class: 'card' },
                  children:
                    (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                    + [itemList { items:: c.items }],
                },
              };

              local column = {
                local c = self,
                cards:: error 'Column requires cards',
                html: {
                  element: 'div',
                  attributes: { class: 'list-column' },
                  children: [card.html for card in c.cards],
                },
              };

              local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

              local distribute(cards, count) =
                local target = lineCount(cards) / count;
                std.foldl(
                  function(columns, card)
                    local last = columns[std.length(columns) - 1];
                    if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                    then columns + [[card]]
                    else columns[:std.length(columns) - 1] + [last + [card]],
                  cards,
                  [[]]
                );

              {
                local c = self,
                items:: error 'List requires items',
                groups:: [],
                columns:: 1,
                style:: '',
                local cards =
                  (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
                  + [card { title:: group.title, items:: group.items } for group in c.groups],
                html: [
                  { element: 'style', children: [style] },
                  {
                    element: 'aside',
                    attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                    children:
                      if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                      else [card.html for card in cards],
                  },
                ],
              };
            local yaml =
              local yaml = {
                local c = self,

                indent(depth)::
                  std.join('', std.makeArray(depth * 2, function(_) ' ')),

                scalar(v)::
                  if std.type(v) == 'null' then 'null'
                  else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
                  else if std.type(v) == 'object' then '{}'
                  else if std.type(v) == 'array' then '[]'
                  else '%s' % v,

                at(links, k)::
                  if std.isObject(links) && std.isString(k) then std.get(links, k, null)
                  else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
                  else null,

                href(target)::
                  if std.isString(target) then target
                  else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
                  else null,

                link(target, children, style)::
                  local href = c.href(target);
                  if href == null then { element: 'span', attributes: { style: style }, children: children }
                  else { element: 'a', attributes: { href: href, style: style }, children: children },

                key(k, target)::
                  c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

                value(v, target)::
                  if c.href(target) == null then c.scalar(v)
                  else c.link(target, [c.scalar(v)], 'color: inherit'),

                isMultiline(v)::
                  std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

                leaf:: {
                  local l = self,
                  prefix:: [],
                  data:: error 'leaf requires data',
                  target:: null,
                  depth:: 0,
                  html:
                    if !c.isMultiline(l.data) then
                      [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                    else
                      local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                      local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                      local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                      [{ element: 'div', children: l.prefix + [indicator] }] + [
                        { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                        for line in lines
                      ],
                },

                isLeaf(value)::
                  !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

                mapLeaves(value, fn, path=[])::
                  if c.isLeaf(value) then fn(path, value)
                  else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
                  else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

                row(key, value, links, depth, bullet)::
                  if !c.isLeaf(value) then
                    [{ element: 'div', children: [
                      c.indent(depth),
                      bullet,
                      c.key(key, null),
                      ':',
                    ] }] + c.children(value, links, depth + 1)
                  else
                    (c.leaf {
                       prefix:: [
                         c.indent(depth),
                         bullet,
                         c.key(key, c.at(links, 'key')),
                         ': ',
                       ],
                       data:: value,
                       target:: c.at(links, 'value'),
                       depth:: depth,
                     }).html,

                children(value, links, depth)::
                  if std.type(value) == 'object' then
                    std.flatMap(
                      function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                      std.objectKeysValues(value)
                    )
                  else
                    std.flatMap(
                      function(i)
                        local item = value[i];
                        local itemLinks = c.at(links, i);
                        if std.type(item) == 'object' then
                          local kvs = std.objectKeysValues(item);
                          c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                          std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                        else
                          (c.leaf {
                             prefix:: [c.indent(depth), '- '],
                             data:: item,
                             target:: c.at(itemLinks, 'value'),
                             depth:: depth,
                           }).html,
                      std.range(0, std.length(value) - 1)
                    ),
              };

              local style = |||
                .yaml {
                  white-space: pre-wrap;
                  word-break: break-all;
                }
                .yaml a {
                  text-decoration: none;
                }
                .yaml a:hover {
                  text-decoration: underline;
                }
              |||;

              {
                local c = self,
                data:: error 'Yaml requires data',
                embeddedLinks:: null,
                mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
                html: [
                  { element: 'style', children: [style] },
                  { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
                ],
              };

            local style = |||
              .resource {
                display: flex;
                flex-wrap: wrap;
                align-items: flex-start;
                gap: 0.25em;
              }
              .resource > .yaml,
              .resource > .tree {
                flex: 1 1 0;
                min-width: 0;
              }
              .resource.stacked {
                flex-direction: column;
                flex-wrap: nowrap;
              }
              .resource.stacked > .yaml,
              .resource.stacked > .tree {
                flex: none;
              }
            |||;

            {
              local c = self,
              data:: error 'Resource requires data',
              content:: yaml { data:: c.data },
              items:: [],
              groups:: [],
              columns:: 1,
              stacked:: false,
              local links =
                if std.length(c.items) > 0 || std.length(c.groups) > 0 then
                  [list { items:: c.items, groups:: c.groups, columns:: c.columns, style:: ' min-width: 8em;' }]
                else [],
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'div',
                  attributes: { class: if c.stacked then 'resource stacked' else 'resource' },
                  children: if c.stacked then [c.content] + links else links + [c.content],
                },
              ],
            },
          failure:
            local style = |||
              @scope (.failure-card) {
                :scope.card {
                  display: inline-flex;
                  flex-direction: column;
                  gap: 0.5em;
                  padding: 0.75em 1em;
                  border-color: var(--error-color);
                  font-family: monospace;
                }
                .failure-title {
                  margin: 0;
                  color: var(--error-color);
                  font-weight: bold;
                }
                .failure-message {
                  margin: 0;
                  white-space: pre-wrap;
                  overflow-wrap: anywhere;
                }
              }
            |||;

            {
              local c = self,
              failure:: error 'Failure requires failure',
              local code = std.get(c.failure, 'code', null),
              local reason = std.get(c.failure, 'reason', null),
              local message = std.get(c.failure, 'message', null),
              local title = std.join(' ', [std.toString(part) for part in [code, reason] if part != null && part != '']),
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'div',
                  attributes: { class: 'card failure-card', role: 'alert' },
                  children: [
                    { element: 'p', attributes: { class: 'failure-title' }, children: [if title == '' then 'Failure' else title] },
                  ] + (
                    if message == null || message == '' then []
                    else [{ element: 'p', attributes: { class: 'failure-message' }, children: [std.toString(message)] }]
                  ),
                },
              ],
            },
          breadcrumbs:
            local isVar(seg) = std.length(seg) > 0 && seg[0] == '$';
            local varName(seg) = std.substr(seg, 1, std.length(seg) - 1);
            local varValue(node, name) =
              if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else std.get(node, name, '');

            local style = |||
              @scope (.breadcrumbs) {
                :scope {
                  font-family: monospace;
                  display: flex;
                  flex-wrap: wrap;
                  align-items: center;
                  gap: 0.4em;
                  width: fit-content;
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.5em 0.75em;
                }
                a {
                  color: var(--primary-color);
                  text-decoration: none;
                  border-radius: 0.5em;
                }
                a:hover {
                  text-decoration: underline;
                }
                a:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                .key {
                  opacity: 0.55;
                }
                .sep {
                  opacity: 0.4;
                }
                .current {
                  color: var(--on-background-color);
                }
              }
            |||;

            local crumbInner = {
              local c = self,
              name:: null,
              value:: error 'crumbInner requires value',
              html:
                if c.name == null then [c.value]
                else [{ element: 'span', attributes: { class: 'key' }, children: [c.name + '/'] }, c.value],
            };

            {
              local c = self,
              pathTemplate:: [],
              node:: {},
              local crumbs =
                std.foldl(
                  function(acc, seg)
                    local entry =
                      if isVar(seg) then
                        local v = varName(seg);
                        local val = std.toString(varValue(c.node, v));
                        { url: acc.url + '/' + v + '/' + val, name: v, value: val }
                      else
                        { url: acc.url + '/' + seg, name: null, value: seg };
                    {
                      url: entry.url,
                      crumbs: acc.crumbs + [{ name: entry.name, value: entry.value, queryPath: entry.url }],
                    },
                  c.pathTemplate,
                  { url: '/root', crumbs: [{ name: null, value: 'root', queryPath: '/root' }] }
                ).crumbs,
              html:
                if std.length(c.pathTemplate) == 0 then []
                else [
                  { element: 'style', children: [style] },
                  {
                    element: 'nav',
                    attributes: { class: 'breadcrumbs' },
                    children: std.flattenArrays([
                      (if i > 0 then [{ element: 'span', attributes: { class: 'sep' }, children: ['›'] }] else []) +
                      [
                        if i == std.length(crumbs) - 1
                        then { element: 'span', attributes: { class: 'current' }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] }
                        else { element: 'a', attributes: { href: crumbs[i].queryPath }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] },
                      ]
                      for i in std.range(0, std.length(crumbs) - 1)
                    ]),
                  },
                ],
            },
          action:
            local controlsLib =
              local text(value) = if value == null then null else std.toString(value);

              local option = {
                local c = self,
                value:: error 'option requires a value',
                selected:: false,
                html: {
                  element: 'option',
                  attributes: { value: c.value, selected: c.selected },
                  children: [c.value],
                },
              };

              local numberControl = {
                local c = self,
                name:: error 'numberControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
                },
              };

              local textControl = {
                local c = self,
                name:: error 'textControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'text', name: c.name, value: c.value },
                },
              };

              local selectControl = {
                local c = self,
                name:: error 'selectControl requires a name',
                options:: error 'selectControl requires options',
                value:: null,
                local current = if c.value == null then '' else std.toString(c.value),
                html: {
                  element: 'select',
                  attributes: { name: c.name },
                  children: [
                    option { value:: v, selected:: v == current }
                    for v in [''] + c.options
                  ],
                },
              };

              local multiSelectControl = {
                local c = self,
                name:: error 'multiSelectControl requires a name',
                options:: error 'multiSelectControl requires options',
                value:: null,
                local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
                html: {
                  element: 'select',
                  attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                  children: [
                    option { value:: v, selected:: std.member(current, v) }
                    for v in c.options
                  ],
                },
              };

              local repeatedTextControl = {
                local c = self,
                name:: error 'repeatedTextControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                  for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
                ],
              };

              local hiddenControl = {
                local c = self,
                name:: error 'hiddenControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                  for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
                ],
              };

              local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

              local itemSpec(spec) =
                local items = std.get(spec, 'items', 'string');
                if std.isObject(items) then items else { type: items };

              local scalarTypes = ['number', 'string', 'boolean'];

              local scalarControl = {
                local c = self,
                spec:: error 'scalarControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(c.spec),
                html:
                  if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                  else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                  else (textControl { name:: c.name, value:: c.value }).html,
              };

              local arrayControl = {
                local c = self,
                spec:: error 'arrayControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(itemSpec(c.spec)),
                html:
                  if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else (repeatedTextControl { name:: c.name, value:: c.value }).html,
              };

              {
                scalarTypes: scalarTypes,
                scalarControl: scalarControl,
                arrayControl: arrayControl,
                hiddenControl: hiddenControl,
              };
            local script = |||
              function isDirty(controls) {
                return Array.prototype.some.call(controls, function (control) {
                  if (control.options) {
                    const defaultIndex = Array.prototype.findIndex.call(control.options, function (option) {
                      return option.defaultSelected;
                    });
                    return control.selectedIndex !== Math.max(defaultIndex, 0);
                  }
                  return control.value !== control.defaultValue;
                });
              }

              if (typeof HTMLElement !== 'undefined') {
                class ActionCard extends HTMLElement {
                  connectedCallback() {
                    this.update = this.update.bind(this);
                    this.addEventListener('input', this.update);
                    this.addEventListener('change', this.update);
                    window.addEventListener('pageshow', this.update);
                    this.update();
                  }

                  disconnectedCallback() {
                    window.removeEventListener('pageshow', this.update);
                  }

                  update() {
                    const apply = this.querySelector('form.apply button');
                    if (!apply) return;
                    apply.disabled = isDirty(this.querySelectorAll('form.params input, form.params select'));
                  }
                }

                if (!customElements.get('action-card')) customElements.define('action-card', ActionCard);
              }

              if (typeof module !== 'undefined' && module.exports) {
                module.exports = { isDirty };
              }
            |||;

            local style = |||
              @scope (.action) {
                :scope {
                  font-family: monospace;
                  display: inline-flex;
                  flex-direction: column;
                  align-items: flex-start;
                  gap: 0.75em;
                  padding: 0.5em;
                }
                p {
                  margin: 0;
                }
                form {
                  margin: 0;
                }
                form.params {
                  display: flex;
                  flex-direction: column;
                  gap: 0.5em;
                }
                label {
                  display: flex;
                  align-items: baseline;
                  gap: 0.75em;
                }
                input, select {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.3em 0.6em;
                }
                input:focus, select:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                .issue {
                  color: var(--error-color);
                }
                .issue.hint {
                  color: inherit;
                  opacity: 0.6;
                }
                .planned {
                  opacity: 0.6;
                }
                .buttons {
                  display: flex;
                  gap: 0.5em;
                  align-self: flex-end;
                }
                button {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.4em 1em;
                  cursor: pointer;
                }
                button:hover {
                  color: var(--primary-color);
                  border-color: var(--primary-color);
                }
                button:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                button:disabled {
                  opacity: 0.4;
                  cursor: not-allowed;
                }
                button:disabled:hover {
                  color: var(--on-background-color);
                  border-color: var(--border-color);
                }
              }
            |||;

            local paramsFormId = 'action-params';

            local planned = {
              local c = self,
              at:: error 'planned requires at',
              html: {
                element: 'p',
                attributes: { class: 'planned' },
                children: [
                  'Planned ',
                  { element: 'time', attributes: { datetime: c.at }, children: [std.strReplace(std.substr(c.at, 0, 19), 'T', ' ')] },
                ],
              },
            };

            local issue = {
              local c = self,
              message:: error 'issue requires a message',
              hint:: false,
              html: {
                element: 'p',
                attributes: { class: if c.hint then 'issue hint' else 'issue' },
                children: [c.message],
              },
            };

            local field = {
              local c = self,
              spec:: error 'field requires a spec',
              params:: {},
              initialValues:: {},
              issues:: [],
              local name = c.spec.name,
              local present = std.objectHas(c.params, name),
              local initial = std.objectHas(c.initialValues, name),
              local value = if present then c.params[name] else if initial then c.initialValues[name] else null,
              html:
                if std.member(controlsLib.scalarTypes, c.spec.type) then [{
                  element: 'label',
                  children: [
                    { element: 'span', children: [name] },
                    controlsLib.scalarControl { spec:: c.spec, value:: value },
                  ],
                }] + [
                  issue { message:: i.message, hint:: !present }
                  for i in c.issues
                  if present || !initial
                ]
                else controlsLib.hiddenControl { name:: name, value:: value },
            };

            local paramsForm = {
              local c = self,
              paramSpecs:: [],
              params:: {},
              initialValues:: {},
              issues:: [],
              html: {
                element: 'form',
                attributes: { id: paramsFormId, class: 'params', method: 'get', autocomplete: 'off' },
                children: [
                  field {
                    spec:: spec,
                    params:: c.params,
                    initialValues:: c.initialValues,
                    issues:: [i for i in c.issues if std.get(i, 'param', null) == spec.name],
                  }
                  for spec in c.paramSpecs
                ],
              },
            };

            local planButton = {
              html: {
                element: 'button',
                attributes: { type: 'submit', form: paramsFormId },
                children: ['Plan'],
              },
            };

            local applyForm = {
              local c = self,
              evaluationId:: error 'applyForm requires an evaluationId',
              label:: 'Apply',
              html: {
                element: 'form',
                attributes: { class: 'apply', method: 'post', action: '/exec' },
                children: [
                  { element: 'input', attributes: { type: 'hidden', name: 'evaluationId', value: c.evaluationId } },
                  { element: 'button', attributes: { type: 'submit' }, children: [c.label] },
                ],
              },
            };

            {
              local c = self,
              evaluationId:: error 'Action requires an evaluationId',
              evaluatedAt:: '',
              summary:: '',
              label:: 'Apply',
              paramSpecs:: [],
              params:: {},
              initialValues:: {},
              action:: null,
              local hasParams = std.length(c.paramSpecs) > 0,
              local issues = if c.action != null && std.objectHas(c.action, 'issues') then c.action.issues else [],
              local applicable = c.action != null && !std.objectHas(c.action, 'issues'),
              local paramNames = [spec.name for spec in c.paramSpecs if std.member(controlsLib.scalarTypes, spec.type)],
              local formIssues = [i for i in issues if !std.member(paramNames, std.get(i, 'param', null))],
              html: [
                { element: 'style', children: [style] },
              ] + (if hasParams then [{ element: 'script', children: [{ html: script }] }] else []) + [
                {
                  element: 'action-card',
                  attributes: { class: 'action card' },
                  children:
                    (if c.summary != '' then [{ element: 'p', children: [c.summary] }] else []) +
                    (if c.evaluatedAt != '' then [planned { at:: c.evaluatedAt }] else []) +
                    [
                      issue { message:: if std.objectHas(i, 'param') then '%s: %s' % [i.param, i.message] else i.message }
                      for i in formIssues
                    ] +
                    (if hasParams then [paramsForm { paramSpecs:: c.paramSpecs, params:: c.params, initialValues:: c.initialValues, issues:: issues }] else []) +
                    [{
                      element: 'div',
                      attributes: { class: 'buttons' },
                      children:
                        (if hasParams then [planButton] else []) +
                        (if applicable then [applyForm { evaluationId:: c.evaluationId, label:: c.label }] else []),
                    }],
                },
              ],
            },
          params:
            local controlsLib =
              local text(value) = if value == null then null else std.toString(value);

              local option = {
                local c = self,
                value:: error 'option requires a value',
                selected:: false,
                html: {
                  element: 'option',
                  attributes: { value: c.value, selected: c.selected },
                  children: [c.value],
                },
              };

              local numberControl = {
                local c = self,
                name:: error 'numberControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
                },
              };

              local textControl = {
                local c = self,
                name:: error 'textControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'text', name: c.name, value: c.value },
                },
              };

              local selectControl = {
                local c = self,
                name:: error 'selectControl requires a name',
                options:: error 'selectControl requires options',
                value:: null,
                local current = if c.value == null then '' else std.toString(c.value),
                html: {
                  element: 'select',
                  attributes: { name: c.name },
                  children: [
                    option { value:: v, selected:: v == current }
                    for v in [''] + c.options
                  ],
                },
              };

              local multiSelectControl = {
                local c = self,
                name:: error 'multiSelectControl requires a name',
                options:: error 'multiSelectControl requires options',
                value:: null,
                local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
                html: {
                  element: 'select',
                  attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                  children: [
                    option { value:: v, selected:: std.member(current, v) }
                    for v in c.options
                  ],
                },
              };

              local repeatedTextControl = {
                local c = self,
                name:: error 'repeatedTextControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                  for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
                ],
              };

              local hiddenControl = {
                local c = self,
                name:: error 'hiddenControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                  for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
                ],
              };

              local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

              local itemSpec(spec) =
                local items = std.get(spec, 'items', 'string');
                if std.isObject(items) then items else { type: items };

              local scalarTypes = ['number', 'string', 'boolean'];

              local scalarControl = {
                local c = self,
                spec:: error 'scalarControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(c.spec),
                html:
                  if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                  else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                  else (textControl { name:: c.name, value:: c.value }).html,
              };

              local arrayControl = {
                local c = self,
                spec:: error 'arrayControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(itemSpec(c.spec)),
                html:
                  if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else (repeatedTextControl { name:: c.name, value:: c.value }).html,
              };

              {
                scalarTypes: scalarTypes,
                scalarControl: scalarControl,
                arrayControl: arrayControl,
                hiddenControl: hiddenControl,
              };

            local style = |||
              @scope (.table-params) {
                :scope.card {
                  padding: 0.25em;
                }
                :scope {
                  font-family: monospace;
                }
                summary {
                  cursor: pointer;
                  color: var(--primary-color);
                  padding: 0.3em 0.4em;
                  user-select: none;
                }
                form {
                  display: flex;
                  flex-direction: column;
                  align-items: flex-start;
                  gap: 0.75em;
                  margin: 0;
                  padding: 0.3em 0.4em 0.6em;
                }
                .group {
                  display: flex;
                  flex-direction: column;
                  gap: 0.3em;
                }
                .group-title {
                  opacity: 0.6;
                }
                .fields {
                  display: flex;
                  flex-wrap: wrap;
                  align-items: flex-end;
                  gap: 0.5em 1em;
                }
                label {
                  display: flex;
                  flex-direction: column;
                  gap: 0.2em;
                }
                .values {
                  display: flex;
                  flex-direction: column;
                  gap: 0.2em;
                }
                input, select {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.3em 0.6em;
                }
                input:focus, select:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                .buttons {
                  display: flex;
                  align-items: center;
                  gap: 0.75em;
                }
                button {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.3em 1em;
                  cursor: pointer;
                }
                button:hover, button:focus {
                  color: var(--primary-color);
                  border-color: var(--primary-color);
                }
                a {
                  color: var(--primary-color);
                }
              }
            |||;

            local isSet(value) = value != null && value != '' && value != [];

            local roleOf(spec) = std.get(spec, 'role', null);

            local field = {
              local c = self,
              spec:: error 'field requires a spec',
              value:: null,
              html: {
                element: 'label',
                children: [
                  { element: 'span', children: [c.spec.name] },
                  if c.spec.type == 'array' then {
                    element: 'div',
                    attributes: { class: 'values' },
                    children: [controlsLib.arrayControl { spec:: c.spec, value:: c.value }],
                  }
                  else controlsLib.scalarControl { spec:: c.spec, value:: c.value },
                ],
              },
            };

            local group = {
              local c = self,
              title:: error 'group requires a title',
              specs:: error 'group requires specs',
              params:: {},
              html: {
                element: 'div',
                attributes: { class: 'group' },
                children: [
                  { element: 'span', attributes: { class: 'group-title' }, children: [c.title] },
                  {
                    element: 'div',
                    attributes: { class: 'fields' },
                    children: [field { spec:: spec, value:: std.get(c.params, spec.name, null) } for spec in c.specs],
                  },
                ],
              },
            };

            local clearLink = {
              local c = self,
              href:: error 'clearLink requires an href',
              html: { element: 'a', attributes: { href: c.href }, children: ['Clear'] },
            };

            {
              local c = self,
              paramSpecs:: [],
              params:: {},
              clearHref:: null,
              open:: true,
              local filterSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'filter'],
              local sortSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'sort'],
              local keptSpecs = [spec for spec in c.paramSpecs if !std.member(['filter', 'sort', 'pagination'], roleOf(spec))],
              local active = std.length([spec for spec in filterSpecs + sortSpecs if isSet(std.get(c.params, spec.name, null))]),
              local hasFilters = std.length(filterSpecs) > 0,
              local hasSort = std.length(sortSpecs) > 0,
              local title = if hasFilters && hasSort then 'Filter & sort' else if hasFilters then 'Filter' else 'Sort',
              visible:: hasFilters || hasSort,
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'details',
                  attributes: { class: 'card table-params', open: c.open || active > 0 },
                  children: [
                    { element: 'summary', children: [title + (if active > 0 then ' (%d)' % active else '')] },
                    {
                      element: 'form',
                      attributes: { method: 'get' },
                      children:
                        (if hasFilters then [group { title:: 'Filter', specs:: filterSpecs, params:: c.params }] else []) +
                        (if hasSort then [group { title:: 'Sort', specs:: sortSpecs, params:: c.params }] else []) +
                        [controlsLib.hiddenControl { name:: spec.name, value:: std.get(c.params, spec.name, null) } for spec in keptSpecs] +
                        [{
                          element: 'div',
                          attributes: { class: 'buttons' },
                          children:
                            [{ element: 'button', attributes: { type: 'submit' }, children: ['Apply'] }] +
                            (if active > 0 && c.clearHref != null then [clearLink { href:: c.clearHref }] else []),
                        }],
                    },
                  ],
                },
              ],
            },
        };
        local html = {
          manifestHtml(tree): std.native('invoke:html')('manifestHtml', [tree]),
        };

        local isNode(value) =
          std.type(value) == 'object' && std.objectHas(value, '_node') && std.objectHasAll(value, '_queryPath');

        local collectNeighbors(obj, textPrefix='', exclude=[], linkStrings=false, parent=[]) =
          std.flatMap(
            function(k)
              if std.member(exclude, k) || std.substr(k, 0, 1) == '_' then []
              else
                local value = obj[k];
                local textPath = if textPrefix == '' then k else '%s/%s' % [textPrefix, k];
                if isNode(value) then [{ link: value._queryPath, text: textPath, name:: k, parent:: parent }]
                else if std.type(value) == 'object' then collectNeighbors(value, textPath, exclude, linkStrings, parent + [k])
                else if linkStrings && std.type(value) == 'string' then [{ link: value, text: textPath, external: true, name:: k, parent:: parent }]
                else [],
            std.objectFields(obj)
          );

        local linksItems(obj) =
          local links = std.get(obj, 'links', {});
          if std.type(links) != 'object' then []
          else std.flatMap(
            function(k)
              local value = links[k];
              if isNode(value) then [{ link: value._queryPath, text: k }]
              else if std.type(value) == 'string' then [{ link: value, text: k, external: true }]
              else [],
            std.objectFields(links)
          );

        local filterItems(obj, title, items) =
          local hidden = std.get(std.get(std.get(obj, 'list', {}), 'hiddenItems', {}), title, []);
          [item for item in items if !std.member(hidden, item.text)];

        local groupByParent(prefix, items) =
          if std.all([std.length(item.parent) == 0 for item in items]) then [{ title: prefix, items: items }]
          else
            local titleOf(item) = std.join('/', [prefix] + item.parent);
            [
              { title: title, items: [item { text: item.name } for item in items if titleOf(item) == title] }
              for title in std.set([titleOf(item) for item in items])
            ];

        local linksGroups(obj) =
          local links = std.get(obj, 'links', {});
          if std.type(links) != 'object' then []
          else std.flatMap(
            function(k)
              local value = links[k];
              if std.type(value) == 'object' && !isNode(value) then [
                group
                for parent in groupByParent(k, collectNeighbors(value, linkStrings=true))
                for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
              ]
              else [],
            std.objectFields(links)
          );

        local curatedLinks(obj) =
          std.set([
            item.link
            for item in linksItems(obj) + std.flatMap(function(group) group.items, linksGroups(obj))
          ]);

        local neighborKeys(obj) = [
          k
          for k in std.objectFields(obj)
          if !std.member(['data', '_view', 'links'], k) && std.substr(k, 0, 1) != '_' && std.type(obj[k]) == 'object'
        ];

        local nodeGroupsSpec(obj) = std.get(std.get(obj, 'list', {}), 'nodeGroups', {});

        local nodeGroupedKeys(obj) =
          local spec = nodeGroupsSpec(obj);
          std.set(std.flattenArrays([spec[title] for title in std.objectFields(spec)]));

        local neighborItems(obj) =
          local curated = curatedLinks(obj);
          local grouped = nodeGroupedKeys(obj);
          filterItems(obj, '', [
            { link: obj[k]._queryPath, text: k }
            for k in neighborKeys(obj)
            if isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated) && !std.setMember(k, grouped)
          ] + linksItems(obj));

        local nodeGroups(obj) =
          local spec = nodeGroupsSpec(obj);
          local curated = curatedLinks(obj);
          [
            group
            for title in std.objectFields(spec)
            for group in [{
              title: title,
              items: filterItems(obj, title, [
                { link: obj[k]._queryPath, text: k }
                for k in spec[title]
                if std.objectHas(obj, k) && isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated)
              ]),
            }]
            if std.length(group.items) > 0
          ];

        local childGroups(obj) =
          local curated = curatedLinks(obj);
          [
            group
            for k in neighborKeys(obj)
            if !isNode(obj[k])
            for parent in groupByParent(k, [item for item in collectNeighbors(obj[k]) if !std.setMember(item.link, curated)])
            for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
            if std.length(group.items) > 0
          ];

        local orderGroups(groups, order) =
          local rank = { [order[i]]: i for i in std.range(0, std.length(order) - 1) };
          local keyed = [
            { group: groups[i], key: std.get(rank, groups[i].title, std.length(order) + i) }
            for i in std.range(0, std.length(groups) - 1)
          ];
          [entry.group for entry in std.sort(keyed, function(entry) entry.key)];

        local neighborGroups(obj) =
          local list = std.get(obj, 'list', {});
          local hidden = std.get(list, 'hiddenGroups', []);
          [
            group
            for group in orderGroups(linksGroups(obj) + childGroups(obj) + nodeGroups(obj), std.get(list, 'groupOrder', []))
            if !std.member(hidden, group.title)
          ];

        local safeGet(obj, path) =
          std.foldl(
            function(acc, k)
              if acc != null && std.isObject(acc) && std.objectHasAll(acc, k) then acc[k] else null,
            path,
            obj
          );

        local baseView = {
          local n = self,
          _view:: {
            fragment: error 'view requires a fragment',
            page: c.page {
              fragment:: n._view.fragment,
              breadcrumbs:: c.breadcrumbs { pathTemplate:: std.get($, '_pathTemplate', []), node:: $ },
            },
            html: html.manifestHtml(self.page),
          },
        };

        local listView = baseView {
          _view+:: {
            fragment: c.list {
              items:: neighborItems($),
              groups:: neighborGroups($),
              columns:: std.get(std.get($, 'list', {}), 'columns', 1),
            },
          },
        };

        local yamlView = baseView {
          _view+:: {
            fragment: c.yaml { data:: $.data },
          },
        };

        local columnValue(item, col) =
          if std.objectHasAll(col, 'value') then col.value(item) else safeGet(item, col.path);

        local isAlphanumeric(ch) =
          (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9');

        local labelWords(label) = [
          word
          for word in std.split(std.join('', [if isAlphanumeric(ch) then ch else ' ' for ch in std.stringChars(label)]), ' ')
          if word != ''
        ];

        local lowerCamelCase(label) =
          local parts = labelWords(std.toString(label));
          if std.length(parts) == 0 then ''
          else std.asciiLower(parts[0]) + std.join('', [std.asciiUpper(part[0]) + part[1:] for part in parts[1:]]);

        local columnKey(col) = std.get(col, 'key', lowerCamelCase(col.label));

        local projectItem(item, columns) = {
          [col.key]: value
          for col in columns
          for value in [columnValue(item, col)]
          if value != null
        };

        local tableView = baseView {
          data:: error 'table requires data',
          local table = std.get($, 'table', {}),
          local at = std.get(table, 'at', ['items']),
          local columns = [col { key: columnKey(col) } for col in std.get(table, 'columns', [])],
          local found = safeGet($.data, at),
          local dataItems = if std.isArray(found) then found else [],
          items: [projectItem(item, columns) for item in dataItems],
          local specs = std.get($, '_paramSpecs', []),
          local params = std.get($, '_params', {}),
          local droppedNames = [spec.name for spec in specs if std.member(['filter', 'sort', 'pagination'], std.get(spec, 'role', null))],
          local cleared = $ { _params: { [k]: params[k] for k in std.objectFields(params) if !std.member(droppedNames, k) } },
          _view+:: {
            fragment:
              c.table {
                items:: $.items,
                columns:: columns,
                rowLinks:: linkspecs.rowLinksFor($, std.get($, 'linkSpecs', []), at),
                pagination:: std.get(std.get($, 'links', {}), 'pagination', null),
                params:: c.params {
                  paramSpecs:: specs,
                  params:: params,
                  open:: std.get(std.get(table, 'params', {}), 'open', true),
                  clearHref:: if std.objectHasAll(cleared, '_queryPath') then cleared._queryPath else null,
                },
              },
          },
        };

        local treeView = baseView {
          _view+:: {
            fragment:
              local tree = std.get($, 'tree', {});
              c.resource {
                items:: neighborItems($),
                groups:: neighborGroups($),
                columns:: std.get(std.get($, 'list', {}), 'columns', 1),
                content:: c.tree {
                  nodes:: std.get(tree, 'nodes', []),
                  item:: std.get(tree, 'item', super.item),
                },
              },
          },
        };

        local resourceView = baseView {
          _view+:: {
            fragment: c.resource {
              data:: $.data,
              items:: neighborItems($),
              groups:: neighborGroups($),
              columns:: std.get(std.get($, 'list', {}), 'columns', 1),
              stacked:: std.get(std.get($, 'resource', {}), 'stacked', false),
            },
          },
        };

        local actionView = baseView {
          _view+:: {
            fragment: c.action {
              evaluationId:: std.get($, '_evaluationId', ''),
              evaluatedAt:: std.get($, '_evaluatedAt', ''),
              summary:: std.get($, '_summary', ''),
              paramSpecs:: std.get($, '_paramSpecs', []),
              params:: std.get($, '_params', {}),
              initialValues:: std.get($, '_paramInitialValues', {}),
              action:: std.get($, '_action', null),
            },
          },
        };

        local failureView = failure.withFailure {
          _view+:: {
            fragment: if $._failure != null then c.failure { failure:: $._failure } else super.fragment,
          },
        };

        local withNode = {
          view+: failureView,
          node: self.view + linkspecs.withLinkSpecs,
        };

        {
          default: { view: listView } + withNode,
          list: { view: listView, component: c.list } + withNode,
          table: { view: tableView, component: c.table } + withNode,
          tree: { view: treeView, component: c.tree } + withNode,
          yaml: { view: yamlView, component: c.yaml } + withNode,
          resource: { view: resourceView, component: c.resource } + withNode,
          action: { view: actionView, component: c.action } + withNode,
          failure: { view: failureView, component: c.failure },
          page: { component: c.page },
          breadcrumbs: { component: c.breadcrumbs },
        };
      local time = {
        now(): std.native('invoke:time')('now', []),
        addDuration(epochMs, spec): std.native('invoke:time')('addDuration', [epochMs, spec]),
        parse(value, layout): std.native('invoke:time')('parse', [value, layout]),
        format(epochMs, layout): std.native('invoke:time')('format', [epochMs, layout]),
      };

      local defaultColors = {
        fatal: '#8a3a3a',
        critical: '#8a3a3a',
        'error': '#a35454',
        warn: '#b0902f',
        warning: '#b0902f',
        info: '#5a7a94',
        debug: '#7a7a7a',
        trace: '#6a6a6a',
      };

      local style = |||
        @scope (.logs) {
          :scope {
            font-family: monospace;
            display: flex;
            flex-direction: column;
            gap: 0.1em;
            min-width: 32em;
            align-items: flex-start;
          }
          .log-entry {
            border-left: 0.25em solid var(--border-color);
            border-radius: 0.25em;
          }
          .log-row {
            display: flex;
            align-items: baseline;
            gap: 0.5em;
            padding: 0.1em 0.4em;
            list-style: none;
          }
          .log-row::-webkit-details-marker {
            display: none;
          }
          :scope.logs-tabular .log-header,
          :scope.logs-tabular .log-row {
            display: grid;
            gap: 0 0.75em;
            align-items: baseline;
          }
          :scope.logs-tabular .log-header {
            color: var(--primary-color);
            font-weight: bold;
            padding: 0.1em 0.4em;
          }
          details.log-entry > summary.log-row {
            cursor: pointer;
          }
          details.log-entry > summary.log-row:hover {
            background-color: var(--container-low-color);
            border-radius: 0.25em;
          }
          .log-time {
            color: var(--primary-color);
            white-space: nowrap;
            opacity: 0.8;
          }
          a.log-time {
            text-decoration: none;
          }
          a.log-time:hover {
            text-decoration: underline;
          }
          .log-body {
            white-space: pre-wrap;
            word-break: break-all;
          }
          .log-cell {
            white-space: nowrap;
          }
          .log-detail {
            padding: 0 0.4em 0.3em;
          }
          .logs-empty {
            opacity: 0.6;
          }
        }
      |||;

      local valueAt(fields, path) =
        std.foldl(function(acc, seg) if std.isObject(acc) then std.get(acc, seg, null) else null, path, fields);

      local cellText(fields, path) =
        local value = valueAt(fields, path);
        if value == null then '' else std.toString(value);

      local logRow = {
        local r = self,
        record:: error 'LogRow requires record',
        colors:: {},
        timeFormat:: error 'LogRow requires timeFormat',
        link:: null,
        columns:: [],
        template:: null,
        embeddedLinks:: null,
        local rec = r.record,
        local fields = std.get(rec, 'fields', {}),
        local expandable = std.length(fields) > 0,
        local tabular = std.length(r.columns) > 0,
        local color = std.get(r.colors, std.asciiLower(std.get(rec, 'severity', '')), null),
        local timeText = time.format(rec.timestamp, r.timeFormat),
        local timeEl =
          if r.link != null then { element: 'a', attributes: { class: 'log-time', href: r.link }, children: [timeText] }
          else { element: 'span', attributes: { class: 'log-time' }, children: [timeText] },
        local cells =
          if tabular then
            [timeEl] + [
              { element: 'span', attributes: { class: 'log-cell' }, children: [cellText(fields, col)] }
              for col in r.columns
            ]
          else
            [timeEl, { element: 'span', attributes: { class: 'log-body' }, children: [std.get(rec, 'body', '')] }],
        local rowAttrs = { class: 'log-row' } + (if tabular then { style: 'grid-template-columns: %s' % r.template } else {}),
        local entryAttrs = { class: 'log-entry' } + (if color != null then { style: 'border-left-color: %s' % color } else {}),
        html:
          if expandable then {
            element: 'details',
            attributes: entryAttrs,
            children: [
              { element: 'summary', attributes: rowAttrs, children: cells },
              {
                element: 'div',
                attributes: { class: 'log-detail' },
                children: [
                  a.yaml.component {
                    data:: fields,
                    embeddedLinks:: if r.embeddedLinks == null then null else std.get(r.embeddedLinks, 'fields', null),
                  },
                ],
              },
            ],
          } else {
            element: 'div',
            attributes: entryAttrs,
            children: [
              { element: 'div', attributes: rowAttrs, children: cells },
            ],
          },
      };

      {
        local c = self,
        records:: error 'Logs requires records',
        colors:: defaultColors,
        timeFormat:: '2006-01-02 15:04:05.000',
        links:: {},
        columns:: [],
        embeddedLinks:: [],
        local tabular = std.length(c.columns) > 0,
        local fieldWidth(col) = std.foldl(
          function(m, rec) std.max(m, std.length(cellText(std.get(rec, 'fields', {}), col))),
          c.records,
          std.length(std.join('.', col)),
        ),
        local template =
          if tabular then std.join(' ', ['%dch' % std.length(c.timeFormat)] + ['%dch' % fieldWidth(col) for col in c.columns])
          else null,
        html: [
          { element: 'style', children: [style] },
          {
            element: 'div',
            attributes: { class: 'logs card' + (if tabular then ' logs-tabular' else '') },
            children:
              (if tabular then [{
                 element: 'div',
                 attributes: { class: 'log-header', style: 'grid-template-columns: %s' % template },
                 children: [{ element: 'span', children: ['time'] }] + [{ element: 'span', children: [std.join('.', col)] } for col in c.columns],
               }] else [])
              + (
                if std.length(c.records) == 0 then
                  [{ element: 'div', attributes: { class: 'logs-empty' }, children: ['No logs'] }]
                else
                  [
                    logRow {
                      record:: c.records[i],
                      colors:: c.colors,
                      timeFormat:: c.timeFormat,
                      link:: std.get(c.links, std.get(c.records[i], 'id', ''), null),
                      columns:: c.columns,
                      template:: template,
                      embeddedLinks:: if i < std.length(c.embeddedLinks) then c.embeddedLinks[i] else null,
                    }
                    for i in std.range(0, std.length(c.records) - 1)
                  ]
              ),
          },
        ],
      };

    local encodePath(path) = std.join('/', [std.strReplace(std.strReplace(seg, '~', '~0'), '/', '~1') for seg in path]);
    local decodePath(s) = [std.strReplace(std.strReplace(seg, '~1', '/'), '~0', '~') for seg in std.split(s, '/')];

    function(query, timeRange, record=null)
      {
        local n = self,
        datasource:: 'default',
        type:: 'logql',
        expr:: error 'Logs requires expr',
        columns:: [],
        columnLinks:: false,
        _paramSpecs: timeRange.paramSpecs + [{
          name: 'columns',
          type: 'array',
          items: 'string',
          default: [encodePath(if std.isString(col) then [col] else col) for col in n.columns],
        }],
        _telemetryItems:: [{ type: n.type, expr: n.expr }],
        response:: query(n.datasource, n._telemetryItems, n._params.from, n._params.to),
        data: n.response,
        local records = std.reverse(std.sort(
          std.get(n.response.results[0], 'records', []),
          function(rec) rec.timestamp
        )),
        links:
          if record == null then {}
          else {
            [rec.id]: record.graphNode { type: n.type, datasource: n.datasource, id: rec.id }
            for rec in records
            if std.get(rec, 'id', '') != ''
          },
        _view:: {
          local columnLink(path, value) =
            if std.isObject(value) || std.isArray(value) then null
            else if std.any([std.isNumber(seg) for seg in path]) || std.member(n._params.columns, encodePath(path)) then null
            else { key: n { _params+: { columns: n._params.columns + [encodePath(path)] } } },
          local embeddedLinks =
            if n.columnLinks then [
              { fields: a.yaml.component.mapLeaves(std.get(rec, 'fields', {}), columnLink) }
              for rec in records
            ] else [],
          local hasRecords = std.length(records) > 0,
          local nav = timeRange.element {
            from:: n._params.from,
            to:: n._params.to,
            resultTo:: if hasRecords then records[0].timestamp else null,
            resultFrom:: if hasRecords then records[std.length(records) - 1].timestamp else null,
          },
          fragment: [
            timeRange.script.html,
            nav.html,
            logs {
              records:: records,
              links:: { [id]: n.links[id]._queryPath for id in std.objectFields(n.links) },
              columns:: [decodePath(col) for col in n._params.columns],
              embeddedLinks:: embeddedLinks,
            },
            nav.html,
          ],
          page: a.page.component {
            fragment:: n._view.fragment,
            breadcrumbs:: a.breadcrumbs.component { pathTemplate:: std.get(n, '_pathTemplate', []), node:: n },
          },
          html: html.manifestHtml(self.page),
        },
      } + a.failure.view;
  local nodesLogrecordLib =
    local ui =
      local failure =
        local isFailure(value) = std.isObject(value) && std.objectHas(value, '_failure');

        {
          isFailure: isFailure,
          withFailure: {
            _failure:: if isFailure(std.get(self, 'response')) then self.response._failure else null,
          },
        };
      local linkspecs =
        local url(u) = std.native('invoke:url')('format', [u]);

        local walk(current, remaining) =
          if std.length(remaining) == 0 then
            if std.type(current) == 'array' then current else [current]
          else
            local next =
              if std.type(current) == 'object' then std.get(current, remaining[0], null)
              else null;
            if next == null then []
            else if std.type(next) == 'array' then
              std.flatMap(function(item) walk(item, remaining[1:]), next)
            else
              walk(next, remaining[1:]);

        local itemPath(item, path) =
          std.foldl(
            function(acc, seg) if std.type(acc) == 'object' then std.get(acc, seg, null) else null,
            path,
            item
          );

        local keyLabels(keySegs, item) = [
          if std.objectHas(seg, 'const') then seg.const else std.toString(itemPath(item, seg.path))
          for seg in keySegs
        ];

        local nestEntries(entries, depth) =
          local nestGroup(group) =
            local ending = [e for e in group if std.length(e.labels) == depth + 1];
            local deeper = [e for e in group if std.length(e.labels) > depth + 1];
            if std.length(deeper) == 0 then ending[std.length(ending) - 1].value
            else if std.length(ending) == 0 then nestEntries(deeper, depth + 1)
            else ending[std.length(ending) - 1].value + nestEntries(deeper, depth + 1);
          local sorted = std.sort(entries, function(e) e.labels[depth]);
          local n = std.length(sorted);
          local starts = [i for i in std.range(0, n - 1) if i == 0 || sorted[i].labels[depth] != sorted[i - 1].labels[depth]];
          local bounds = starts + [n];
          {
            [sorted[bounds[j]].labels[depth]]: nestGroup(sorted[bounds[j]:bounds[j + 1]])
            for j in std.range(0, std.length(starts) - 1)
          };

        local splitPrefix(valueSegs) =
          if std.length(valueSegs) == 0 then { prefix: [], suffix: [] }
          else if std.objectHas(valueSegs[0], 'param') || std.objectHas(valueSegs[0], 'path') then { prefix: [], suffix: valueSegs }
          else
            local rest = splitPrefix(valueSegs[1:]);
            { prefix: [valueSegs[0]] + rest.prefix, suffix: rest.suffix };

        local originValue(node, name) =
          if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else node[name];

        local resolveBase(root, node, prefixSegs) =
          std.foldl(
            function(acc, seg)
              if std.objectHas(seg, 'const') then acc[seg.const]
              else acc[seg.origin](std.toString(originValue(node, seg.origin))),
            prefixSegs,
            root
          );

        local resolveKey(spec, item) =
          if std.type(spec) == 'string' then spec
          else
            local raw = itemPath(item, spec.path);
            if std.objectHas(spec, 'transform') then spec.transform(raw) else raw;

        local resolveFromBase(base, item, suffixSegs) =
          std.foldl(
            function(acc, seg)
              if std.objectHas(seg, 'param') then
                acc[resolveKey(seg.param, item)](std.toString(itemPath(item, seg.path)))
              else if std.objectHas(seg, 'const') then
                acc[seg.const]
              else
                acc[resolveKey(seg, item)],
            suffixSegs,
            base
          );

        local resolvable(item, valueSegs) =
          std.all(
            [itemPath(item, seg.path) != null for seg in valueSegs if std.objectHas(seg, 'path')] +
            [
              itemPath(item, seg.param.path) != null
              for seg in valueSegs
              if std.objectHas(seg, 'param') && std.type(seg.param) == 'object'
            ]
          );

        local resolveLiteralSegment(node, item, seg) =
          if std.objectHas(seg, 'const') then seg.const
          else if std.objectHas(seg, 'origin') then std.toString(originValue(node, seg.origin))
          else resolveKey(seg, item);

        local resolveLiteralSegments(node, item, segs) =
          std.foldl(function(acc, seg) acc + resolveLiteralSegment(node, item, seg), segs, '');

        local resolveUrl(node, item, literal) =
          local query = std.get(literal, 'query', {});
          url({
            scheme: std.get(literal, 'scheme', null),
            host: resolveLiteralSegments(node, item, std.get(literal, 'host', [])),
            path: [resolveLiteralSegment(node, item, seg) for seg in std.get(literal, 'path', [])],
            params: { [k]: resolveLiteralSegments(node, item, query[k]) for k in std.objectFields(query) },
          });

        local urlSegments(literal) =
          std.get(literal, 'host', []) + std.get(literal, 'path', [])
          + std.flattenArrays([literal.query[k] for k in std.objectFields(std.get(literal, 'query', {}))]);

        local specEntries(node, spec, root) =
          if std.type(spec.value) == 'object' then
            local segs = urlSegments(spec.value);
            [
              if resolvable(item, segs)
              then { labels: keyLabels(spec.keys, item), value: resolveUrl(node, item, spec.value) }
              else null
              for item in walk(node.data, spec.at)
            ]
          else
            local split = splitPrefix(spec.value);
            local base = resolveBase(root, node, split.prefix);
            [
              if resolvable(item, spec.value)
              then { labels: keyLabels(spec.keys, item), value: resolveFromBase(base, item, split.suffix) }
              else null
              for item in walk(node.data, spec.at)
            ];

        local linksFromEntries(entriesPerSpec) =
          local entries = [e for entries in entriesPerSpec for e in entries if e != null];
          if std.length(entries) == 0 then {} else nestEntries(entries, 0);

        local buildLinks(node, specs, root=import 'root') =
          linksFromEntries([specEntries(node, spec, root) for spec in specs]);

        local rowLinksFor(node, specs, at) =
          local matches = [i for i in std.range(0, std.length(specs) - 1) if specs[i].at == at];
          if std.length(matches) == 0 then []
          else
            local entries =
              if std.objectHasAll(node, '_linkEntries') then node._linkEntries[matches[0]]
              else specEntries(node, specs[matches[0]], import 'root');
            [if e == null then null else e.value for e in entries];

        {
          buildLinks: buildLinks,
          rowLinksFor: rowLinksFor,
          withLinkSpecs: {
            linkSpecs:: [],
            _linkEntries:: [specEntries(self, spec, import 'root') for spec in self.linkSpecs],
            links: linksFromEntries(self._linkEntries),
          },
        };
      local c = {
        list:
          local style = |||
            @scope (.list) {
              :scope {
                font-family: monospace;
                display: inline-flex;
                flex-direction: column;
                gap: 0.25em;
              }
              a {
                color: var(--primary-color);
                border-radius: 0.5em;
              }
              a:hover {
                text-decoration: none;
              }
              a:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              ul {
                list-style: none;
                margin: 0;
                padding: 0;
              }
              :scope.columns {
                flex-direction: row;
                flex-wrap: wrap;
                align-items: flex-start;
              }
              .list-column {
                display: flex;
                flex-direction: column;
                gap: 0.25em;
              }
            }
          |||;

          local itemList = {
            local c = self,
            items:: error 'ItemList requires items',
            html: {
              element: 'ul',
              children: [
                {
                  element: 'li',
                  children: [{
                    element: 'a',
                    attributes: { href: item.link } + (
                      if std.get(item, 'external', false)
                      then { target: '_blank', rel: 'noopener noreferrer' }
                      else {}
                    ),
                    children: [item.text],
                  }],
                }
                for item in c.items
              ],
            },
          };

          local card = {
            local c = self,
            title:: null,
            items:: error 'Card requires items',
            lines:: std.length(c.items) + (if c.title == null then 0 else 1),
            html: {
              element: 'nav',
              attributes: { class: 'card' },
              children:
                (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                + [itemList { items:: c.items }],
            },
          };

          local column = {
            local c = self,
            cards:: error 'Column requires cards',
            html: {
              element: 'div',
              attributes: { class: 'list-column' },
              children: [card.html for card in c.cards],
            },
          };

          local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

          local distribute(cards, count) =
            local target = lineCount(cards) / count;
            std.foldl(
              function(columns, card)
                local last = columns[std.length(columns) - 1];
                if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                then columns + [[card]]
                else columns[:std.length(columns) - 1] + [last + [card]],
              cards,
              [[]]
            );

          {
            local c = self,
            items:: error 'List requires items',
            groups:: [],
            columns:: 1,
            style:: '',
            local cards =
              (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
              + [card { title:: group.title, items:: group.items } for group in c.groups],
            html: [
              { element: 'style', children: [style] },
              {
                element: 'aside',
                attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                children:
                  if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                  else [card.html for card in cards],
              },
            ],
          },
        table:
          local style = |||
            @scope (.table-card) {
              :scope.card {
                padding: 0.25em;
              }
              :scope {
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.5em;
              }
            }
            @scope (.table) {
              :scope {
                border-collapse: separate;
                border-spacing: 0;
                font-family: monospace;
              }
              th {
                color: var(--primary-color);
                font-weight: bold;
                padding: 0.3em 0.4em;
                cursor: pointer;
                user-select: none;
                white-space: nowrap;
              }
              th:hover {
                text-decoration: underline;
              }
              th.sort-asc::after {
                content: ' ↑';
              }
              th.sort-desc::after {
                content: ' ↓';
              }
              td {
                padding: 0;
                border-top: 2px solid transparent;
                border-bottom: 2px solid transparent;
              }
              td:first-child {
                border-left: 2px solid transparent;
              }
              td:last-child {
                border-right: 2px solid transparent;
              }
              td > * {
                display: block;
                box-sizing: border-box;
                height: 100%;
                padding: 0.3em 0.4em;
              }
              td > a {
                text-decoration: none;
                color: var(--on-background-color);
              }
              tbody tr:has(a):hover {
                background-color: var(--container-low-color);
              }
              tbody tr:has(a:focus) td {
                background-color: var(--container-low-color);
                border-color: var(--primary-color);
              }
              tbody tr:has(a:focus) td:first-child {
                border-radius: 0.8em 0 0 0.8em;
              }
              tbody tr:has(a:focus) td:last-child {
                border-radius: 0 0.8em 0.8em 0;
              }
              td > a:focus {
                outline: none;
              }
              td.empty {
                text-align: center;
                opacity: 0.6;
              }
            }
            @scope (.table-pagination) {
              :scope {
                display: flex;
                align-items: stretch;
                width: fit-content;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                overflow: hidden;
                background: var(--container-low-color);
                font-family: monospace;
              }
              a, span.disabled {
                display: flex;
                align-items: center;
                justify-content: center;
                line-height: 1;
                width: 2.6rem;
                height: 2.6rem;
                font-size: 1.4em;
                border-right: 1px solid var(--border-color);
                text-decoration: none;
                color: var(--on-background-color);
              }
              a:last-child, span.disabled:last-child {
                border-right: none;
              }
              a:hover {
                background-color: var(--background-color);
              }
              span.disabled {
                opacity: 0.4;
              }
            }
          |||;

          local sortScript = |||
            (function () {
              if (window.__tableSortBound) return;
              window.__tableSortBound = true;

              var observer = null;

              function headers(table) {
                return Array.prototype.slice.call(table.querySelectorAll('thead th'));
              }

              function cellText(row, i) {
                var td = row.children[i];
                return td ? td.textContent.trim() : '';
              }

              function compare(a, b) {
                var na = Number(a);
                var nb = Number(b);
                if (a !== '' && b !== '' && !isNaN(na) && !isNaN(nb)) return na - nb;
                return a.localeCompare(b);
              }

              function apply(table) {
                var ths = headers(table);
                ths.forEach(function (th) { th.classList.remove('sort-asc', 'sort-desc'); });
                var tbody = table.querySelector('tbody');
                if (!tbody || tbody.querySelector('td.empty')) return;
                var rows = Array.prototype.slice.call(tbody.querySelectorAll('tr'));
                rows.forEach(function (r, idx) { if (r.dataset.order === undefined) r.dataset.order = String(idx); });
                var key = window.hashParams.get('sort');
                var desc = window.hashParams.get('dir') === 'desc';
                var i = -1;
                ths.forEach(function (th, idx) { if (th.dataset.col === key) i = idx; });
                if (i >= 0) ths[i].classList.add(desc ? 'sort-desc' : 'sort-asc');
                rows.sort(function (a, b) {
                  if (i < 0) return Number(a.dataset.order) - Number(b.dataset.order);
                  var r = compare(cellText(a, i), cellText(b, i));
                  return desc ? -r : r;
                });
                rows.forEach(function (r) { tbody.appendChild(r); });
              }

              function applyAll() {
                if (observer) observer.disconnect();
                document.querySelectorAll('table.table').forEach(apply);
                if (observer) {
                  var target = document.getElementById('node') || document.body;
                  if (target) observer.observe(target, { childList: true, subtree: true });
                }
              }

              document.addEventListener('click', function (e) {
                var th = e.target.closest ? e.target.closest('th') : null;
                if (!th || !th.dataset.col) return;
                var table = th.closest('table.table');
                if (!table) return;
                var key = th.dataset.col;
                var curKey = window.hashParams.get('sort');
                var curDesc = window.hashParams.get('dir') === 'desc';
                if (curKey !== key) {
                  window.hashParams.set('sort', key);
                  window.hashParams.remove('dir');
                } else if (!curDesc) {
                  window.hashParams.set('dir', 'desc');
                } else {
                  window.hashParams.remove('sort');
                  window.hashParams.remove('dir');
                }
                applyAll();
              });

              function init() {
                observer = new MutationObserver(applyAll);
                applyAll();
              }

              if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
              else init();
            })();
          |||;

          local slug(label) = std.asciiLower(std.strReplace(std.toString(label), ' ', '-'));

          local cellText(item, col) =
            local val = std.get(item, col.key, null);
            if val == null then '' else std.toString(val);

          local rowHref(target) =
            if std.type(target) == 'object' && std.objectHasAll(target, '_queryPath')
            then target._queryPath
            else null;

          local cell = {
            local c = self,
            item:: error 'Cell requires item',
            col:: error 'Cell requires col',
            href:: null,
            first:: true,
            local text = cellText(c.item, c.col),
            html:
              if c.href == null then
                { element: 'span', children: [text] }
              else
                { element: 'a', attributes: { href: c.href } + (if c.first then {} else { tabindex: '-1' }), children: [text] },
          };

          local emptyRow = {
            local c = self,
            columnCount:: error 'EmptyRow requires columnCount',
            html: {
              element: 'tr',
              children: [{
                element: 'td',
                attributes: { class: 'empty', colspan: std.max(1, c.columnCount) },
                children: [{ element: 'span', children: ['No items'] }],
              }],
            },
          };

          local navLink = {
            local c = self,
            icon:: error 'NavLink requires icon',
            title:: error 'NavLink requires title',
            href:: null,
            html:
              if c.href == null then
                { element: 'span', attributes: { class: 'disabled', title: c.title }, children: [c.icon] }
              else
                { element: 'a', attributes: { href: c.href, title: c.title }, children: [c.icon] },
          };

          local paginationDirections = [
            { key: 'first', icon: '«', title: 'First page' },
            { key: 'prev', icon: '‹', title: 'Previous page' },
            { key: 'next', icon: '›', title: 'Next page' },
            { key: 'last', icon: '»', title: 'Last page' },
          ];

          local paginationNav = {
            local c = self,
            pagination:: null,
            local links = if c.pagination == null then {} else c.pagination,
            visible:: std.length(std.objectFields(links)) > 0,
            html: {
              element: 'div',
              attributes: { class: 'table-pagination' },
              children: [
                local target = std.get(links, dir.key, null);
                (navLink {
                   icon:: dir.icon,
                   title:: dir.title,
                   href:: if target == null then null else target._queryPath,
                 }).html
                for dir in paginationDirections
              ],
            },
          };

          {
            local c = self,
            items:: error 'Table requires items',
            columns:: [],
            rowLinks:: [],
            pagination:: null,
            params:: null,
            local rows = if std.isArray(c.items) then c.items else [],
            local nav = paginationNav { pagination:: c.pagination },
            html: [
              { element: 'style', children: [style] },
            ] + (if c.params != null && c.params.visible then [c.params] else []) + [
              {
                element: 'div',
                attributes: { class: 'card table-card' },
                children: [
                  {
                    element: 'table',
                    attributes: { class: 'table' },
                    children: [
                      {
                        element: 'thead',
                        children: [{
                          element: 'tr',
                          children: [
                            { element: 'th', attributes: { 'data-col': slug(col.label) }, children: [col.label] }
                            for col in c.columns
                          ],
                        }],
                      },
                      {
                        element: 'tbody',
                        children:
                          if std.length(rows) == 0 then [emptyRow { columnCount:: std.length(c.columns) }]
                          else [
                            local item = rows[r];
                            local href = rowHref(if r < std.length(c.rowLinks) then c.rowLinks[r] else null);
                            {
                              element: 'tr',
                              children: [
                                { element: 'td', children: [cell { item:: item, col:: c.columns[i], href:: href, first:: i == 0 }] }
                                for i in std.range(0, std.length(c.columns) - 1)
                              ],
                            }
                            for r in std.range(0, std.length(rows) - 1)
                          ],
                      },
                    ],
                  },
                ] + (if nav.visible then [nav.html] else []),
              },
              { element: 'script', children: [{ html: sortScript }] },
            ],
          },
        tree:
          local style = |||
            @scope (.tree) {
              :scope {
                font-family: monospace;
                display: block;
                overflow-x: auto;
                line-height: 1.3;
              }
              ul {
                list-style: none;
                margin: 0;
                padding: 0;
              }
              li {
                white-space: pre;
              }
              a {
                color: var(--primary-color);
              }
              a:hover {
                text-decoration: none;
              }
              .prefix {
                opacity: 0.4;
                user-select: none;
              }
              .detail {
                opacity: 0.55;
                margin-left: 0.75em;
                font-size: 0.85em;
              }
            }
          |||;

          local link = {
            local c = self,
            node:: error 'Link requires a node',
            html: {
              element: 'a',
              attributes: { href: c.node.link },
              children: [c.node.text],
            },
          };

          local rowsOf(nodes, indent, root) = std.flatMap(
            function(i)
              local node = nodes[i];
              local last = i == std.length(nodes) - 1;
              [{
                node: node,
                prefix: if root then '' else indent + (if last then '╰─ ' else '├─ '),
              }] + rowsOf(
                std.get(node, 'children', []),
                if root then '' else indent + (if last then '   ' else '│  '),
                false,
              ),
            std.range(0, std.length(nodes) - 1)
          );

          local row = {
            local c = self,
            prefix:: error 'Row requires a prefix',
            item:: error 'Row requires an item',
            html: {
              element: 'li',
              children: [
                { element: 'span', attributes: { class: 'prefix' }, children: [c.prefix] },
                c.item,
              ],
            },
          };

          local rowList = {
            local c = self,
            rows:: error 'RowList requires rows',
            item:: error 'RowList requires an item',
            html: {
              element: 'ul',
              children: [
                row { prefix:: r.prefix, item:: c.item { node:: r.node } }
                for r in c.rows
              ],
            },
          };

          {
            local c = self,
            nodes:: error 'Tree requires nodes',
            item:: link,
            html: [
              { element: 'style', children: [style] },
              {
                element: 'section',
                attributes: { class: 'tree card' },
                children: [rowList { rows:: rowsOf(c.nodes, '', true), item:: c.item }],
              },
            ],
          },
        yaml:
          local yaml = {
            local c = self,

            indent(depth)::
              std.join('', std.makeArray(depth * 2, function(_) ' ')),

            scalar(v)::
              if std.type(v) == 'null' then 'null'
              else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
              else if std.type(v) == 'object' then '{}'
              else if std.type(v) == 'array' then '[]'
              else '%s' % v,

            at(links, k)::
              if std.isObject(links) && std.isString(k) then std.get(links, k, null)
              else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
              else null,

            href(target)::
              if std.isString(target) then target
              else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
              else null,

            link(target, children, style)::
              local href = c.href(target);
              if href == null then { element: 'span', attributes: { style: style }, children: children }
              else { element: 'a', attributes: { href: href, style: style }, children: children },

            key(k, target)::
              c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

            value(v, target)::
              if c.href(target) == null then c.scalar(v)
              else c.link(target, [c.scalar(v)], 'color: inherit'),

            isMultiline(v)::
              std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

            leaf:: {
              local l = self,
              prefix:: [],
              data:: error 'leaf requires data',
              target:: null,
              depth:: 0,
              html:
                if !c.isMultiline(l.data) then
                  [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                else
                  local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                  local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                  local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                  [{ element: 'div', children: l.prefix + [indicator] }] + [
                    { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                    for line in lines
                  ],
            },

            isLeaf(value)::
              !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

            mapLeaves(value, fn, path=[])::
              if c.isLeaf(value) then fn(path, value)
              else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
              else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

            row(key, value, links, depth, bullet)::
              if !c.isLeaf(value) then
                [{ element: 'div', children: [
                  c.indent(depth),
                  bullet,
                  c.key(key, null),
                  ':',
                ] }] + c.children(value, links, depth + 1)
              else
                (c.leaf {
                   prefix:: [
                     c.indent(depth),
                     bullet,
                     c.key(key, c.at(links, 'key')),
                     ': ',
                   ],
                   data:: value,
                   target:: c.at(links, 'value'),
                   depth:: depth,
                 }).html,

            children(value, links, depth)::
              if std.type(value) == 'object' then
                std.flatMap(
                  function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                  std.objectKeysValues(value)
                )
              else
                std.flatMap(
                  function(i)
                    local item = value[i];
                    local itemLinks = c.at(links, i);
                    if std.type(item) == 'object' then
                      local kvs = std.objectKeysValues(item);
                      c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                      std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                    else
                      (c.leaf {
                         prefix:: [c.indent(depth), '- '],
                         data:: item,
                         target:: c.at(itemLinks, 'value'),
                         depth:: depth,
                       }).html,
                  std.range(0, std.length(value) - 1)
                ),
          };

          local style = |||
            .yaml {
              white-space: pre-wrap;
              word-break: break-all;
            }
            .yaml a {
              text-decoration: none;
            }
            .yaml a:hover {
              text-decoration: underline;
            }
          |||;

          {
            local c = self,
            data:: error 'Yaml requires data',
            embeddedLinks:: null,
            mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
            html: [
              { element: 'style', children: [style] },
              { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
            ],
          },
        page:
          local pageStyle = |||
            * {
              margin: 0;
              padding: 0;
            }
            :root {
              color-scheme: light dark;
              --primary-color: light-dark(#0451a5, #569cd6);
              --error-color: light-dark(#c62828, #f48771);
              --on-background-color: light-dark(
                color-mix(in srgb, var(--primary-color) 12%, black),
                color-mix(in srgb, var(--primary-color) 12%, white)
              );
              --background-color: light-dark(
                color-mix(in srgb, var(--primary-color) 3%, white),
                color-mix(in srgb, var(--primary-color) 8%, black)
              );
              --container-low-color: light-dark(
                color-mix(in srgb, var(--primary-color) 8%, white),
                color-mix(in srgb, var(--primary-color) 15%, black)
              );
              --border-color: light-dark(
                color-mix(in srgb, var(--primary-color) 20%, white),
                color-mix(in srgb, var(--primary-color) 30%, black)
              );
            }
            body {
              background-color: var(--background-color);
              color: var(--on-background-color);
              padding: 0.5em;
            }
            .card {
              display: inline-block;
              border: 1px solid var(--border-color);
              border-radius: 0.5em;
              padding: 0.75em;
            }
            .deck {
              display: contents;
            }
            .deck:has(.breadcrumbs),
            .deck:has(.card ~ .card),
            .deck:has(.list):has(.yaml) {
              display: inline-flex;
              flex-direction: column;
              align-items: flex-start;
              gap: 0.25em;
              border: 1px solid var(--border-color);
              border-radius: 0.5em;
              padding: 0.25em;
            }
          |||;

          local hashScript = |||
            (function () {
              if (window.hashParams) return;

              function read() {
                return new URLSearchParams(window.location.hash.slice(1));
              }

              function serialize(p) {
                var parts = [];
                p.forEach(function (value, key) {
                  parts.push(value === '' ? encodeURIComponent(key) : encodeURIComponent(key) + '=' + encodeURIComponent(value));
                });
                return parts.join('&');
              }

              function write(p) {
                var s = serialize(p);
                var base = window.location.pathname + window.location.search;
                history.replaceState(null, '', s ? base + '#' + s : base);
              }

              window.hashParams = {
                get: function (key) {
                  return read().get(key);
                },
                has: function (key) {
                  return read().has(key);
                },
                set: function (key, value) {
                  var p = read();
                  if (value === null || value === undefined) p.delete(key);
                  else p.set(key, value);
                  write(p);
                },
                remove: function (key) {
                  this.set(key, null);
                },
              };
            })();
          |||;
          local navScript = |||
            (function () {
              if (typeof HTMLElement === 'undefined') return;

              var GROUPS = [
                { key: 'breadcrumbs', title: 'breadcrumbs' },
                { key: 'links', title: 'links' },
                { key: 'table', title: 'table' },
              ];

              function scrapeItems() {
                var items = [];
                document.querySelectorAll('.breadcrumbs a[href]').forEach(function (a) {
                  var text = a.textContent.trim();
                  if (text) items.push({ text: text, link: a.href, group: 'breadcrumbs' });
                });
                document.querySelectorAll('.list a[href]').forEach(function (a) {
                  var text = a.textContent.trim();
                  if (text) items.push({ text: text, link: a.href, group: 'links' });
                });
                document.querySelectorAll('.table tbody tr').forEach(function (tr) {
                  var a = tr.querySelector('a[href]');
                  if (!a) return;
                  var text = Array.prototype.map
                    .call(tr.querySelectorAll('td'), function (td) { return td.textContent.trim(); })
                    .filter(Boolean)
                    .join('  ');
                  if (text) items.push({ text: text, link: a.href, group: 'table' });
                });
                return items;
              }

              function isBoundary(ch) {
                return ch === undefined || /[\s_\/\-.]/.test(ch);
              }

              function fuzzyScore(query, text) {
                if (!query) return 0;
                var q = query.toLowerCase();
                var t = text.toLowerCase();
                var score = 0;
                var qi = 0;
                var prev = -2;
                for (var ti = 0; ti < t.length && qi < q.length; ti++) {
                  if (t[ti] === q[qi]) {
                    score += ti === prev + 1 ? 3 : 1;
                    if (isBoundary(t[ti - 1])) score += 2;
                    prev = ti;
                    qi++;
                  }
                }
                return qi === q.length ? score : -1;
              }

              function rank(query, items) {
                if (!query) return items.slice();
                var scored = [];
                for (var i = 0; i < items.length; i++) {
                  var s = fuzzyScore(query, items[i].text);
                  if (s >= 0) scored.push({ item: items[i], score: s, index: i });
                }
                scored.sort(function (a, b) { return b.score - a.score || a.index - b.index; });
                return scored.map(function (e) { return e.item; });
              }

              var template = `
                <style>
                  :host { font-family: monospace; }
                  dialog {
                    border: 1px solid var(--border-color);
                    border-radius: 0.5em;
                    background: var(--background-color);
                    color: var(--on-background-color);
                    padding: 0;
                    width: min(90vw, 42em);
                    margin-top: 12vh;
                    box-shadow: 0 0.5em 2em rgba(0, 0, 0, 0.35);
                  }
                  dialog::backdrop { background: rgba(0, 0, 0, 0.4); }
                  input {
                    width: 100%;
                    box-sizing: border-box;
                    font: inherit;
                    padding: 0.6em 0.75em;
                    border: none;
                    border-bottom: 1px solid var(--border-color);
                    background: transparent;
                    color: inherit;
                    outline: none;
                  }
                  ul { list-style: none; margin: 0; padding: 0.25em; max-height: 50vh; overflow-y: auto; }
                  li {
                    padding: 0.35em 0.5em;
                    border-radius: 0.25em;
                    cursor: pointer;
                    white-space: nowrap;
                    overflow: hidden;
                    text-overflow: ellipsis;
                  }
                  li.selected { background: var(--container-low-color); }
                  li.empty { opacity: 0.6; cursor: default; }
                  li.group {
                    cursor: default;
                    padding: 0.5em 0.5em 0.15em;
                    opacity: 0.5;
                    font-size: 0.85em;
                    text-transform: uppercase;
                    letter-spacing: 0.05em;
                  }
                  li.group:first-child { padding-top: 0.15em; }
                </style>
                <dialog part="modal">
                  <input type="text" autocomplete="off" spellcheck="false" placeholder="Jump to…" />
                  <ul></ul>
                </dialog>
              `;

              class QuickNav extends HTMLElement {
                connectedCallback() {
                  if (!this.shadowRoot) this.attachShadow({ mode: 'open' });
                  this.shadowRoot.innerHTML = template;
                  this.modal = this.shadowRoot.querySelector('dialog');
                  this.input = this.shadowRoot.querySelector('input');
                  this.results = this.shadowRoot.querySelector('ul');
                  this.items = [];
                  this.matches = [];
                  this.itemEls = [];
                  this.selected = 0;

                  this.input.addEventListener('input', function () {
                    this.selected = 0;
                    this.render();
                  }.bind(this));

                  this.modal.addEventListener('keydown', this.onKeydown.bind(this));
                  this.modal.addEventListener('click', function (e) {
                    if (e.target === this.modal) this.closeModal();
                  }.bind(this));
                  this.modal.addEventListener('close', function () {
                    window.hashParams.remove('quick-nav');
                  });

                  if (!window.__quickNavBound) {
                    window.__quickNavBound = true;
                    document.addEventListener('keydown', function (e) {
                      if (e.key !== '/' || e.metaKey || e.ctrlKey || e.altKey) return;
                      var el = document.activeElement;
                      while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
                      var tag = el && el.tagName;
                      if (tag === 'INPUT' || tag === 'TEXTAREA' || (el && el.isContentEditable)) return;
                      var nav = document.querySelector('quick-nav');
                      if (nav && !nav.isOpen()) {
                        e.preventDefault();
                        nav.openModal();
                      }
                    }, true);
                  }

                  if (window.hashParams.has('quick-nav')) {
                    requestAnimationFrame(function () { this.openModal(); }.bind(this));
                  }
                }

                isOpen() {
                  return !!(this.modal && this.modal.open);
                }

                openModal() {
                  this.items = scrapeItems();
                  this.input.value = '';
                  this.selected = 0;
                  this.render();
                  this.modal.showModal();
                  this.input.focus();
                  window.hashParams.set('quick-nav', '');
                }

                closeModal() {
                  if (this.modal.open) this.modal.close();
                }

                onKeydown(e) {
                  if (e.key === 'ArrowDown') {
                    e.preventDefault();
                    this.move(1);
                  } else if (e.key === 'ArrowUp') {
                    e.preventDefault();
                    this.move(-1);
                  } else if (e.key === 'Enter') {
                    e.preventDefault();
                    this.choose(e.shiftKey);
                  }
                }

                move(delta) {
                  if (this.matches.length === 0) return;
                  this.selected = (this.selected + delta + this.matches.length) % this.matches.length;
                  this.highlight();
                }

                choose(keepOpen) {
                  var match = this.matches[this.selected];
                  if (!match) return;
                  window.hashParams.remove('quick-nav');
                  var url = new URL(match.link, window.location.href);
                  url.hash = keepOpen ? 'quick-nav' : '';
                  window.location.href = url.toString();
                }

                highlight() {
                  for (var i = 0; i < this.itemEls.length; i++) {
                    var on = i === this.selected;
                    this.itemEls[i].classList.toggle('selected', on);
                    if (on) this.itemEls[i].scrollIntoView({ block: 'nearest' });
                  }
                }

                render() {
                  var self = this;
                  var ranked = rank(this.input.value.trim(), this.items);
                  this.results.innerHTML = '';
                  this.matches = [];
                  this.itemEls = [];

                  GROUPS.forEach(function (group) {
                    var groupItems = ranked.filter(function (m) { return m.group === group.key; });
                    if (groupItems.length === 0) return;
                    var header = document.createElement('li');
                    header.className = 'group';
                    header.textContent = group.title;
                    self.results.appendChild(header);
                    groupItems.forEach(function (match) {
                      var index = self.matches.length;
                      self.matches.push(match);
                      var li = document.createElement('li');
                      li.textContent = match.text;
                      if (index === self.selected) li.classList.add('selected');
                      li.addEventListener('mousemove', function () {
                        self.selected = index;
                        self.highlight();
                      });
                      li.addEventListener('click', function () {
                        self.selected = index;
                        self.choose();
                      });
                      self.results.appendChild(li);
                      self.itemEls.push(li);
                    });
                  });

                  if (this.matches.length === 0) {
                    var empty = document.createElement('li');
                    empty.className = 'empty';
                    empty.textContent = 'No matches';
                    this.results.appendChild(empty);
                  }
                }
              }

              if (!customElements.get('quick-nav')) customElements.define('quick-nav', QuickNav);
            })();
          |||;

          {
            local c = self,
            fragment:: error 'HtmlPage requires a fragment',
            breadcrumbs:: { html: [] },
            html: [
              { doctype: 'html' },
              {
                element: 'html',
                children: [
                  {
                    element: 'head',
                    children: [
                      { element: 'style', children: [pageStyle] },
                      { element: 'script', children: [{ html: hashScript }] },
                    ],
                  },
                  {
                    element: 'body',
                    children: [
                      { element: 'div', attributes: { class: 'deck' }, children: [c.breadcrumbs, c.fragment] },
                      { element: 'quick-nav' },
                      { element: 'script', children: [{ html: navScript }] },
                    ],
                  },
                ],
              },
            ],
          },
        resource:
          local list =
            local style = |||
              @scope (.list) {
                :scope {
                  font-family: monospace;
                  display: inline-flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
                a {
                  color: var(--primary-color);
                  border-radius: 0.5em;
                }
                a:hover {
                  text-decoration: none;
                }
                a:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                ul {
                  list-style: none;
                  margin: 0;
                  padding: 0;
                }
                :scope.columns {
                  flex-direction: row;
                  flex-wrap: wrap;
                  align-items: flex-start;
                }
                .list-column {
                  display: flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
              }
            |||;

            local itemList = {
              local c = self,
              items:: error 'ItemList requires items',
              html: {
                element: 'ul',
                children: [
                  {
                    element: 'li',
                    children: [{
                      element: 'a',
                      attributes: { href: item.link } + (
                        if std.get(item, 'external', false)
                        then { target: '_blank', rel: 'noopener noreferrer' }
                        else {}
                      ),
                      children: [item.text],
                    }],
                  }
                  for item in c.items
                ],
              },
            };

            local card = {
              local c = self,
              title:: null,
              items:: error 'Card requires items',
              lines:: std.length(c.items) + (if c.title == null then 0 else 1),
              html: {
                element: 'nav',
                attributes: { class: 'card' },
                children:
                  (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                  + [itemList { items:: c.items }],
              },
            };

            local column = {
              local c = self,
              cards:: error 'Column requires cards',
              html: {
                element: 'div',
                attributes: { class: 'list-column' },
                children: [card.html for card in c.cards],
              },
            };

            local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

            local distribute(cards, count) =
              local target = lineCount(cards) / count;
              std.foldl(
                function(columns, card)
                  local last = columns[std.length(columns) - 1];
                  if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                  then columns + [[card]]
                  else columns[:std.length(columns) - 1] + [last + [card]],
                cards,
                [[]]
              );

            {
              local c = self,
              items:: error 'List requires items',
              groups:: [],
              columns:: 1,
              style:: '',
              local cards =
                (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
                + [card { title:: group.title, items:: group.items } for group in c.groups],
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'aside',
                  attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                  children:
                    if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                    else [card.html for card in cards],
                },
              ],
            };
          local yaml =
            local yaml = {
              local c = self,

              indent(depth)::
                std.join('', std.makeArray(depth * 2, function(_) ' ')),

              scalar(v)::
                if std.type(v) == 'null' then 'null'
                else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
                else if std.type(v) == 'object' then '{}'
                else if std.type(v) == 'array' then '[]'
                else '%s' % v,

              at(links, k)::
                if std.isObject(links) && std.isString(k) then std.get(links, k, null)
                else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
                else null,

              href(target)::
                if std.isString(target) then target
                else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
                else null,

              link(target, children, style)::
                local href = c.href(target);
                if href == null then { element: 'span', attributes: { style: style }, children: children }
                else { element: 'a', attributes: { href: href, style: style }, children: children },

              key(k, target)::
                c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

              value(v, target)::
                if c.href(target) == null then c.scalar(v)
                else c.link(target, [c.scalar(v)], 'color: inherit'),

              isMultiline(v)::
                std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

              leaf:: {
                local l = self,
                prefix:: [],
                data:: error 'leaf requires data',
                target:: null,
                depth:: 0,
                html:
                  if !c.isMultiline(l.data) then
                    [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                  else
                    local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                    local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                    local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                    [{ element: 'div', children: l.prefix + [indicator] }] + [
                      { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                      for line in lines
                    ],
              },

              isLeaf(value)::
                !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

              mapLeaves(value, fn, path=[])::
                if c.isLeaf(value) then fn(path, value)
                else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
                else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

              row(key, value, links, depth, bullet)::
                if !c.isLeaf(value) then
                  [{ element: 'div', children: [
                    c.indent(depth),
                    bullet,
                    c.key(key, null),
                    ':',
                  ] }] + c.children(value, links, depth + 1)
                else
                  (c.leaf {
                     prefix:: [
                       c.indent(depth),
                       bullet,
                       c.key(key, c.at(links, 'key')),
                       ': ',
                     ],
                     data:: value,
                     target:: c.at(links, 'value'),
                     depth:: depth,
                   }).html,

              children(value, links, depth)::
                if std.type(value) == 'object' then
                  std.flatMap(
                    function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                    std.objectKeysValues(value)
                  )
                else
                  std.flatMap(
                    function(i)
                      local item = value[i];
                      local itemLinks = c.at(links, i);
                      if std.type(item) == 'object' then
                        local kvs = std.objectKeysValues(item);
                        c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                        std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                      else
                        (c.leaf {
                           prefix:: [c.indent(depth), '- '],
                           data:: item,
                           target:: c.at(itemLinks, 'value'),
                           depth:: depth,
                         }).html,
                    std.range(0, std.length(value) - 1)
                  ),
            };

            local style = |||
              .yaml {
                white-space: pre-wrap;
                word-break: break-all;
              }
              .yaml a {
                text-decoration: none;
              }
              .yaml a:hover {
                text-decoration: underline;
              }
            |||;

            {
              local c = self,
              data:: error 'Yaml requires data',
              embeddedLinks:: null,
              mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
              html: [
                { element: 'style', children: [style] },
                { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
              ],
            };

          local style = |||
            .resource {
              display: flex;
              flex-wrap: wrap;
              align-items: flex-start;
              gap: 0.25em;
            }
            .resource > .yaml,
            .resource > .tree {
              flex: 1 1 0;
              min-width: 0;
            }
            .resource.stacked {
              flex-direction: column;
              flex-wrap: nowrap;
            }
            .resource.stacked > .yaml,
            .resource.stacked > .tree {
              flex: none;
            }
          |||;

          {
            local c = self,
            data:: error 'Resource requires data',
            content:: yaml { data:: c.data },
            items:: [],
            groups:: [],
            columns:: 1,
            stacked:: false,
            local links =
              if std.length(c.items) > 0 || std.length(c.groups) > 0 then
                [list { items:: c.items, groups:: c.groups, columns:: c.columns, style:: ' min-width: 8em;' }]
              else [],
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: if c.stacked then 'resource stacked' else 'resource' },
                children: if c.stacked then [c.content] + links else links + [c.content],
              },
            ],
          },
        failure:
          local style = |||
            @scope (.failure-card) {
              :scope.card {
                display: inline-flex;
                flex-direction: column;
                gap: 0.5em;
                padding: 0.75em 1em;
                border-color: var(--error-color);
                font-family: monospace;
              }
              .failure-title {
                margin: 0;
                color: var(--error-color);
                font-weight: bold;
              }
              .failure-message {
                margin: 0;
                white-space: pre-wrap;
                overflow-wrap: anywhere;
              }
            }
          |||;

          {
            local c = self,
            failure:: error 'Failure requires failure',
            local code = std.get(c.failure, 'code', null),
            local reason = std.get(c.failure, 'reason', null),
            local message = std.get(c.failure, 'message', null),
            local title = std.join(' ', [std.toString(part) for part in [code, reason] if part != null && part != '']),
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: 'card failure-card', role: 'alert' },
                children: [
                  { element: 'p', attributes: { class: 'failure-title' }, children: [if title == '' then 'Failure' else title] },
                ] + (
                  if message == null || message == '' then []
                  else [{ element: 'p', attributes: { class: 'failure-message' }, children: [std.toString(message)] }]
                ),
              },
            ],
          },
        breadcrumbs:
          local isVar(seg) = std.length(seg) > 0 && seg[0] == '$';
          local varName(seg) = std.substr(seg, 1, std.length(seg) - 1);
          local varValue(node, name) =
            if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else std.get(node, name, '');

          local style = |||
            @scope (.breadcrumbs) {
              :scope {
                font-family: monospace;
                display: flex;
                flex-wrap: wrap;
                align-items: center;
                gap: 0.4em;
                width: fit-content;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.5em 0.75em;
              }
              a {
                color: var(--primary-color);
                text-decoration: none;
                border-radius: 0.5em;
              }
              a:hover {
                text-decoration: underline;
              }
              a:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .key {
                opacity: 0.55;
              }
              .sep {
                opacity: 0.4;
              }
              .current {
                color: var(--on-background-color);
              }
            }
          |||;

          local crumbInner = {
            local c = self,
            name:: null,
            value:: error 'crumbInner requires value',
            html:
              if c.name == null then [c.value]
              else [{ element: 'span', attributes: { class: 'key' }, children: [c.name + '/'] }, c.value],
          };

          {
            local c = self,
            pathTemplate:: [],
            node:: {},
            local crumbs =
              std.foldl(
                function(acc, seg)
                  local entry =
                    if isVar(seg) then
                      local v = varName(seg);
                      local val = std.toString(varValue(c.node, v));
                      { url: acc.url + '/' + v + '/' + val, name: v, value: val }
                    else
                      { url: acc.url + '/' + seg, name: null, value: seg };
                  {
                    url: entry.url,
                    crumbs: acc.crumbs + [{ name: entry.name, value: entry.value, queryPath: entry.url }],
                  },
                c.pathTemplate,
                { url: '/root', crumbs: [{ name: null, value: 'root', queryPath: '/root' }] }
              ).crumbs,
            html:
              if std.length(c.pathTemplate) == 0 then []
              else [
                { element: 'style', children: [style] },
                {
                  element: 'nav',
                  attributes: { class: 'breadcrumbs' },
                  children: std.flattenArrays([
                    (if i > 0 then [{ element: 'span', attributes: { class: 'sep' }, children: ['›'] }] else []) +
                    [
                      if i == std.length(crumbs) - 1
                      then { element: 'span', attributes: { class: 'current' }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] }
                      else { element: 'a', attributes: { href: crumbs[i].queryPath }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] },
                    ]
                    for i in std.range(0, std.length(crumbs) - 1)
                  ]),
                },
              ],
          },
        action:
          local controlsLib =
            local text(value) = if value == null then null else std.toString(value);

            local option = {
              local c = self,
              value:: error 'option requires a value',
              selected:: false,
              html: {
                element: 'option',
                attributes: { value: c.value, selected: c.selected },
                children: [c.value],
              },
            };

            local numberControl = {
              local c = self,
              name:: error 'numberControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
              },
            };

            local textControl = {
              local c = self,
              name:: error 'textControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'text', name: c.name, value: c.value },
              },
            };

            local selectControl = {
              local c = self,
              name:: error 'selectControl requires a name',
              options:: error 'selectControl requires options',
              value:: null,
              local current = if c.value == null then '' else std.toString(c.value),
              html: {
                element: 'select',
                attributes: { name: c.name },
                children: [
                  option { value:: v, selected:: v == current }
                  for v in [''] + c.options
                ],
              },
            };

            local multiSelectControl = {
              local c = self,
              name:: error 'multiSelectControl requires a name',
              options:: error 'multiSelectControl requires options',
              value:: null,
              local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
              html: {
                element: 'select',
                attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                children: [
                  option { value:: v, selected:: std.member(current, v) }
                  for v in c.options
                ],
              },
            };

            local repeatedTextControl = {
              local c = self,
              name:: error 'repeatedTextControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
              ],
            };

            local hiddenControl = {
              local c = self,
              name:: error 'hiddenControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
              ],
            };

            local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

            local itemSpec(spec) =
              local items = std.get(spec, 'items', 'string');
              if std.isObject(items) then items else { type: items };

            local scalarTypes = ['number', 'string', 'boolean'];

            local scalarControl = {
              local c = self,
              spec:: error 'scalarControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(c.spec),
              html:
                if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                else (textControl { name:: c.name, value:: c.value }).html,
            };

            local arrayControl = {
              local c = self,
              spec:: error 'arrayControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(itemSpec(c.spec)),
              html:
                if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                else (repeatedTextControl { name:: c.name, value:: c.value }).html,
            };

            {
              scalarTypes: scalarTypes,
              scalarControl: scalarControl,
              arrayControl: arrayControl,
              hiddenControl: hiddenControl,
            };
          local script = |||
            function isDirty(controls) {
              return Array.prototype.some.call(controls, function (control) {
                if (control.options) {
                  const defaultIndex = Array.prototype.findIndex.call(control.options, function (option) {
                    return option.defaultSelected;
                  });
                  return control.selectedIndex !== Math.max(defaultIndex, 0);
                }
                return control.value !== control.defaultValue;
              });
            }

            if (typeof HTMLElement !== 'undefined') {
              class ActionCard extends HTMLElement {
                connectedCallback() {
                  this.update = this.update.bind(this);
                  this.addEventListener('input', this.update);
                  this.addEventListener('change', this.update);
                  window.addEventListener('pageshow', this.update);
                  this.update();
                }

                disconnectedCallback() {
                  window.removeEventListener('pageshow', this.update);
                }

                update() {
                  const apply = this.querySelector('form.apply button');
                  if (!apply) return;
                  apply.disabled = isDirty(this.querySelectorAll('form.params input, form.params select'));
                }
              }

              if (!customElements.get('action-card')) customElements.define('action-card', ActionCard);
            }

            if (typeof module !== 'undefined' && module.exports) {
              module.exports = { isDirty };
            }
          |||;

          local style = |||
            @scope (.action) {
              :scope {
                font-family: monospace;
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.75em;
                padding: 0.5em;
              }
              p {
                margin: 0;
              }
              form {
                margin: 0;
              }
              form.params {
                display: flex;
                flex-direction: column;
                gap: 0.5em;
              }
              label {
                display: flex;
                align-items: baseline;
                gap: 0.75em;
              }
              input, select {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 0.6em;
              }
              input:focus, select:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .issue {
                color: var(--error-color);
              }
              .issue.hint {
                color: inherit;
                opacity: 0.6;
              }
              .planned {
                opacity: 0.6;
              }
              .buttons {
                display: flex;
                gap: 0.5em;
                align-self: flex-end;
              }
              button {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.4em 1em;
                cursor: pointer;
              }
              button:hover {
                color: var(--primary-color);
                border-color: var(--primary-color);
              }
              button:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              button:disabled {
                opacity: 0.4;
                cursor: not-allowed;
              }
              button:disabled:hover {
                color: var(--on-background-color);
                border-color: var(--border-color);
              }
            }
          |||;

          local paramsFormId = 'action-params';

          local planned = {
            local c = self,
            at:: error 'planned requires at',
            html: {
              element: 'p',
              attributes: { class: 'planned' },
              children: [
                'Planned ',
                { element: 'time', attributes: { datetime: c.at }, children: [std.strReplace(std.substr(c.at, 0, 19), 'T', ' ')] },
              ],
            },
          };

          local issue = {
            local c = self,
            message:: error 'issue requires a message',
            hint:: false,
            html: {
              element: 'p',
              attributes: { class: if c.hint then 'issue hint' else 'issue' },
              children: [c.message],
            },
          };

          local field = {
            local c = self,
            spec:: error 'field requires a spec',
            params:: {},
            initialValues:: {},
            issues:: [],
            local name = c.spec.name,
            local present = std.objectHas(c.params, name),
            local initial = std.objectHas(c.initialValues, name),
            local value = if present then c.params[name] else if initial then c.initialValues[name] else null,
            html:
              if std.member(controlsLib.scalarTypes, c.spec.type) then [{
                element: 'label',
                children: [
                  { element: 'span', children: [name] },
                  controlsLib.scalarControl { spec:: c.spec, value:: value },
                ],
              }] + [
                issue { message:: i.message, hint:: !present }
                for i in c.issues
                if present || !initial
              ]
              else controlsLib.hiddenControl { name:: name, value:: value },
          };

          local paramsForm = {
            local c = self,
            paramSpecs:: [],
            params:: {},
            initialValues:: {},
            issues:: [],
            html: {
              element: 'form',
              attributes: { id: paramsFormId, class: 'params', method: 'get', autocomplete: 'off' },
              children: [
                field {
                  spec:: spec,
                  params:: c.params,
                  initialValues:: c.initialValues,
                  issues:: [i for i in c.issues if std.get(i, 'param', null) == spec.name],
                }
                for spec in c.paramSpecs
              ],
            },
          };

          local planButton = {
            html: {
              element: 'button',
              attributes: { type: 'submit', form: paramsFormId },
              children: ['Plan'],
            },
          };

          local applyForm = {
            local c = self,
            evaluationId:: error 'applyForm requires an evaluationId',
            label:: 'Apply',
            html: {
              element: 'form',
              attributes: { class: 'apply', method: 'post', action: '/exec' },
              children: [
                { element: 'input', attributes: { type: 'hidden', name: 'evaluationId', value: c.evaluationId } },
                { element: 'button', attributes: { type: 'submit' }, children: [c.label] },
              ],
            },
          };

          {
            local c = self,
            evaluationId:: error 'Action requires an evaluationId',
            evaluatedAt:: '',
            summary:: '',
            label:: 'Apply',
            paramSpecs:: [],
            params:: {},
            initialValues:: {},
            action:: null,
            local hasParams = std.length(c.paramSpecs) > 0,
            local issues = if c.action != null && std.objectHas(c.action, 'issues') then c.action.issues else [],
            local applicable = c.action != null && !std.objectHas(c.action, 'issues'),
            local paramNames = [spec.name for spec in c.paramSpecs if std.member(controlsLib.scalarTypes, spec.type)],
            local formIssues = [i for i in issues if !std.member(paramNames, std.get(i, 'param', null))],
            html: [
              { element: 'style', children: [style] },
            ] + (if hasParams then [{ element: 'script', children: [{ html: script }] }] else []) + [
              {
                element: 'action-card',
                attributes: { class: 'action card' },
                children:
                  (if c.summary != '' then [{ element: 'p', children: [c.summary] }] else []) +
                  (if c.evaluatedAt != '' then [planned { at:: c.evaluatedAt }] else []) +
                  [
                    issue { message:: if std.objectHas(i, 'param') then '%s: %s' % [i.param, i.message] else i.message }
                    for i in formIssues
                  ] +
                  (if hasParams then [paramsForm { paramSpecs:: c.paramSpecs, params:: c.params, initialValues:: c.initialValues, issues:: issues }] else []) +
                  [{
                    element: 'div',
                    attributes: { class: 'buttons' },
                    children:
                      (if hasParams then [planButton] else []) +
                      (if applicable then [applyForm { evaluationId:: c.evaluationId, label:: c.label }] else []),
                  }],
              },
            ],
          },
        params:
          local controlsLib =
            local text(value) = if value == null then null else std.toString(value);

            local option = {
              local c = self,
              value:: error 'option requires a value',
              selected:: false,
              html: {
                element: 'option',
                attributes: { value: c.value, selected: c.selected },
                children: [c.value],
              },
            };

            local numberControl = {
              local c = self,
              name:: error 'numberControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
              },
            };

            local textControl = {
              local c = self,
              name:: error 'textControl requires a name',
              value:: null,
              html: {
                element: 'input',
                attributes: { type: 'text', name: c.name, value: c.value },
              },
            };

            local selectControl = {
              local c = self,
              name:: error 'selectControl requires a name',
              options:: error 'selectControl requires options',
              value:: null,
              local current = if c.value == null then '' else std.toString(c.value),
              html: {
                element: 'select',
                attributes: { name: c.name },
                children: [
                  option { value:: v, selected:: v == current }
                  for v in [''] + c.options
                ],
              },
            };

            local multiSelectControl = {
              local c = self,
              name:: error 'multiSelectControl requires a name',
              options:: error 'multiSelectControl requires options',
              value:: null,
              local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
              html: {
                element: 'select',
                attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                children: [
                  option { value:: v, selected:: std.member(current, v) }
                  for v in c.options
                ],
              },
            };

            local repeatedTextControl = {
              local c = self,
              name:: error 'repeatedTextControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
              ],
            };

            local hiddenControl = {
              local c = self,
              name:: error 'hiddenControl requires a name',
              value:: null,
              html: [
                { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
              ],
            };

            local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

            local itemSpec(spec) =
              local items = std.get(spec, 'items', 'string');
              if std.isObject(items) then items else { type: items };

            local scalarTypes = ['number', 'string', 'boolean'];

            local scalarControl = {
              local c = self,
              spec:: error 'scalarControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(c.spec),
              html:
                if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                else (textControl { name:: c.name, value:: c.value }).html,
            };

            local arrayControl = {
              local c = self,
              spec:: error 'arrayControl requires a spec',
              name:: c.spec.name,
              value:: null,
              local enum = enumOf(itemSpec(c.spec)),
              html:
                if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                else (repeatedTextControl { name:: c.name, value:: c.value }).html,
            };

            {
              scalarTypes: scalarTypes,
              scalarControl: scalarControl,
              arrayControl: arrayControl,
              hiddenControl: hiddenControl,
            };

          local style = |||
            @scope (.table-params) {
              :scope.card {
                padding: 0.25em;
              }
              :scope {
                font-family: monospace;
              }
              summary {
                cursor: pointer;
                color: var(--primary-color);
                padding: 0.3em 0.4em;
                user-select: none;
              }
              form {
                display: flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.75em;
                margin: 0;
                padding: 0.3em 0.4em 0.6em;
              }
              .group {
                display: flex;
                flex-direction: column;
                gap: 0.3em;
              }
              .group-title {
                opacity: 0.6;
              }
              .fields {
                display: flex;
                flex-wrap: wrap;
                align-items: flex-end;
                gap: 0.5em 1em;
              }
              label {
                display: flex;
                flex-direction: column;
                gap: 0.2em;
              }
              .values {
                display: flex;
                flex-direction: column;
                gap: 0.2em;
              }
              input, select {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 0.6em;
              }
              input:focus, select:focus {
                outline: 2px solid var(--primary-color);
                outline-offset: 2px;
              }
              .buttons {
                display: flex;
                align-items: center;
                gap: 0.75em;
              }
              button {
                font-family: inherit;
                font-size: inherit;
                color: var(--on-background-color);
                background-color: var(--container-low-color);
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.3em 1em;
                cursor: pointer;
              }
              button:hover, button:focus {
                color: var(--primary-color);
                border-color: var(--primary-color);
              }
              a {
                color: var(--primary-color);
              }
            }
          |||;

          local isSet(value) = value != null && value != '' && value != [];

          local roleOf(spec) = std.get(spec, 'role', null);

          local field = {
            local c = self,
            spec:: error 'field requires a spec',
            value:: null,
            html: {
              element: 'label',
              children: [
                { element: 'span', children: [c.spec.name] },
                if c.spec.type == 'array' then {
                  element: 'div',
                  attributes: { class: 'values' },
                  children: [controlsLib.arrayControl { spec:: c.spec, value:: c.value }],
                }
                else controlsLib.scalarControl { spec:: c.spec, value:: c.value },
              ],
            },
          };

          local group = {
            local c = self,
            title:: error 'group requires a title',
            specs:: error 'group requires specs',
            params:: {},
            html: {
              element: 'div',
              attributes: { class: 'group' },
              children: [
                { element: 'span', attributes: { class: 'group-title' }, children: [c.title] },
                {
                  element: 'div',
                  attributes: { class: 'fields' },
                  children: [field { spec:: spec, value:: std.get(c.params, spec.name, null) } for spec in c.specs],
                },
              ],
            },
          };

          local clearLink = {
            local c = self,
            href:: error 'clearLink requires an href',
            html: { element: 'a', attributes: { href: c.href }, children: ['Clear'] },
          };

          {
            local c = self,
            paramSpecs:: [],
            params:: {},
            clearHref:: null,
            open:: true,
            local filterSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'filter'],
            local sortSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'sort'],
            local keptSpecs = [spec for spec in c.paramSpecs if !std.member(['filter', 'sort', 'pagination'], roleOf(spec))],
            local active = std.length([spec for spec in filterSpecs + sortSpecs if isSet(std.get(c.params, spec.name, null))]),
            local hasFilters = std.length(filterSpecs) > 0,
            local hasSort = std.length(sortSpecs) > 0,
            local title = if hasFilters && hasSort then 'Filter & sort' else if hasFilters then 'Filter' else 'Sort',
            visible:: hasFilters || hasSort,
            html: [
              { element: 'style', children: [style] },
              {
                element: 'details',
                attributes: { class: 'card table-params', open: c.open || active > 0 },
                children: [
                  { element: 'summary', children: [title + (if active > 0 then ' (%d)' % active else '')] },
                  {
                    element: 'form',
                    attributes: { method: 'get' },
                    children:
                      (if hasFilters then [group { title:: 'Filter', specs:: filterSpecs, params:: c.params }] else []) +
                      (if hasSort then [group { title:: 'Sort', specs:: sortSpecs, params:: c.params }] else []) +
                      [controlsLib.hiddenControl { name:: spec.name, value:: std.get(c.params, spec.name, null) } for spec in keptSpecs] +
                      [{
                        element: 'div',
                        attributes: { class: 'buttons' },
                        children:
                          [{ element: 'button', attributes: { type: 'submit' }, children: ['Apply'] }] +
                          (if active > 0 && c.clearHref != null then [clearLink { href:: c.clearHref }] else []),
                      }],
                  },
                ],
              },
            ],
          },
      };
      local html = {
        manifestHtml(tree): std.native('invoke:html')('manifestHtml', [tree]),
      };

      local isNode(value) =
        std.type(value) == 'object' && std.objectHas(value, '_node') && std.objectHasAll(value, '_queryPath');

      local collectNeighbors(obj, textPrefix='', exclude=[], linkStrings=false, parent=[]) =
        std.flatMap(
          function(k)
            if std.member(exclude, k) || std.substr(k, 0, 1) == '_' then []
            else
              local value = obj[k];
              local textPath = if textPrefix == '' then k else '%s/%s' % [textPrefix, k];
              if isNode(value) then [{ link: value._queryPath, text: textPath, name:: k, parent:: parent }]
              else if std.type(value) == 'object' then collectNeighbors(value, textPath, exclude, linkStrings, parent + [k])
              else if linkStrings && std.type(value) == 'string' then [{ link: value, text: textPath, external: true, name:: k, parent:: parent }]
              else [],
          std.objectFields(obj)
        );

      local linksItems(obj) =
        local links = std.get(obj, 'links', {});
        if std.type(links) != 'object' then []
        else std.flatMap(
          function(k)
            local value = links[k];
            if isNode(value) then [{ link: value._queryPath, text: k }]
            else if std.type(value) == 'string' then [{ link: value, text: k, external: true }]
            else [],
          std.objectFields(links)
        );

      local filterItems(obj, title, items) =
        local hidden = std.get(std.get(std.get(obj, 'list', {}), 'hiddenItems', {}), title, []);
        [item for item in items if !std.member(hidden, item.text)];

      local groupByParent(prefix, items) =
        if std.all([std.length(item.parent) == 0 for item in items]) then [{ title: prefix, items: items }]
        else
          local titleOf(item) = std.join('/', [prefix] + item.parent);
          [
            { title: title, items: [item { text: item.name } for item in items if titleOf(item) == title] }
            for title in std.set([titleOf(item) for item in items])
          ];

      local linksGroups(obj) =
        local links = std.get(obj, 'links', {});
        if std.type(links) != 'object' then []
        else std.flatMap(
          function(k)
            local value = links[k];
            if std.type(value) == 'object' && !isNode(value) then [
              group
              for parent in groupByParent(k, collectNeighbors(value, linkStrings=true))
              for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
            ]
            else [],
          std.objectFields(links)
        );

      local curatedLinks(obj) =
        std.set([
          item.link
          for item in linksItems(obj) + std.flatMap(function(group) group.items, linksGroups(obj))
        ]);

      local neighborKeys(obj) = [
        k
        for k in std.objectFields(obj)
        if !std.member(['data', '_view', 'links'], k) && std.substr(k, 0, 1) != '_' && std.type(obj[k]) == 'object'
      ];

      local nodeGroupsSpec(obj) = std.get(std.get(obj, 'list', {}), 'nodeGroups', {});

      local nodeGroupedKeys(obj) =
        local spec = nodeGroupsSpec(obj);
        std.set(std.flattenArrays([spec[title] for title in std.objectFields(spec)]));

      local neighborItems(obj) =
        local curated = curatedLinks(obj);
        local grouped = nodeGroupedKeys(obj);
        filterItems(obj, '', [
          { link: obj[k]._queryPath, text: k }
          for k in neighborKeys(obj)
          if isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated) && !std.setMember(k, grouped)
        ] + linksItems(obj));

      local nodeGroups(obj) =
        local spec = nodeGroupsSpec(obj);
        local curated = curatedLinks(obj);
        [
          group
          for title in std.objectFields(spec)
          for group in [{
            title: title,
            items: filterItems(obj, title, [
              { link: obj[k]._queryPath, text: k }
              for k in spec[title]
              if std.objectHas(obj, k) && isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated)
            ]),
          }]
          if std.length(group.items) > 0
        ];

      local childGroups(obj) =
        local curated = curatedLinks(obj);
        [
          group
          for k in neighborKeys(obj)
          if !isNode(obj[k])
          for parent in groupByParent(k, [item for item in collectNeighbors(obj[k]) if !std.setMember(item.link, curated)])
          for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
          if std.length(group.items) > 0
        ];

      local orderGroups(groups, order) =
        local rank = { [order[i]]: i for i in std.range(0, std.length(order) - 1) };
        local keyed = [
          { group: groups[i], key: std.get(rank, groups[i].title, std.length(order) + i) }
          for i in std.range(0, std.length(groups) - 1)
        ];
        [entry.group for entry in std.sort(keyed, function(entry) entry.key)];

      local neighborGroups(obj) =
        local list = std.get(obj, 'list', {});
        local hidden = std.get(list, 'hiddenGroups', []);
        [
          group
          for group in orderGroups(linksGroups(obj) + childGroups(obj) + nodeGroups(obj), std.get(list, 'groupOrder', []))
          if !std.member(hidden, group.title)
        ];

      local safeGet(obj, path) =
        std.foldl(
          function(acc, k)
            if acc != null && std.isObject(acc) && std.objectHasAll(acc, k) then acc[k] else null,
          path,
          obj
        );

      local baseView = {
        local n = self,
        _view:: {
          fragment: error 'view requires a fragment',
          page: c.page {
            fragment:: n._view.fragment,
            breadcrumbs:: c.breadcrumbs { pathTemplate:: std.get($, '_pathTemplate', []), node:: $ },
          },
          html: html.manifestHtml(self.page),
        },
      };

      local listView = baseView {
        _view+:: {
          fragment: c.list {
            items:: neighborItems($),
            groups:: neighborGroups($),
            columns:: std.get(std.get($, 'list', {}), 'columns', 1),
          },
        },
      };

      local yamlView = baseView {
        _view+:: {
          fragment: c.yaml { data:: $.data },
        },
      };

      local columnValue(item, col) =
        if std.objectHasAll(col, 'value') then col.value(item) else safeGet(item, col.path);

      local isAlphanumeric(ch) =
        (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9');

      local labelWords(label) = [
        word
        for word in std.split(std.join('', [if isAlphanumeric(ch) then ch else ' ' for ch in std.stringChars(label)]), ' ')
        if word != ''
      ];

      local lowerCamelCase(label) =
        local parts = labelWords(std.toString(label));
        if std.length(parts) == 0 then ''
        else std.asciiLower(parts[0]) + std.join('', [std.asciiUpper(part[0]) + part[1:] for part in parts[1:]]);

      local columnKey(col) = std.get(col, 'key', lowerCamelCase(col.label));

      local projectItem(item, columns) = {
        [col.key]: value
        for col in columns
        for value in [columnValue(item, col)]
        if value != null
      };

      local tableView = baseView {
        data:: error 'table requires data',
        local table = std.get($, 'table', {}),
        local at = std.get(table, 'at', ['items']),
        local columns = [col { key: columnKey(col) } for col in std.get(table, 'columns', [])],
        local found = safeGet($.data, at),
        local dataItems = if std.isArray(found) then found else [],
        items: [projectItem(item, columns) for item in dataItems],
        local specs = std.get($, '_paramSpecs', []),
        local params = std.get($, '_params', {}),
        local droppedNames = [spec.name for spec in specs if std.member(['filter', 'sort', 'pagination'], std.get(spec, 'role', null))],
        local cleared = $ { _params: { [k]: params[k] for k in std.objectFields(params) if !std.member(droppedNames, k) } },
        _view+:: {
          fragment:
            c.table {
              items:: $.items,
              columns:: columns,
              rowLinks:: linkspecs.rowLinksFor($, std.get($, 'linkSpecs', []), at),
              pagination:: std.get(std.get($, 'links', {}), 'pagination', null),
              params:: c.params {
                paramSpecs:: specs,
                params:: params,
                open:: std.get(std.get(table, 'params', {}), 'open', true),
                clearHref:: if std.objectHasAll(cleared, '_queryPath') then cleared._queryPath else null,
              },
            },
        },
      };

      local treeView = baseView {
        _view+:: {
          fragment:
            local tree = std.get($, 'tree', {});
            c.resource {
              items:: neighborItems($),
              groups:: neighborGroups($),
              columns:: std.get(std.get($, 'list', {}), 'columns', 1),
              content:: c.tree {
                nodes:: std.get(tree, 'nodes', []),
                item:: std.get(tree, 'item', super.item),
              },
            },
        },
      };

      local resourceView = baseView {
        _view+:: {
          fragment: c.resource {
            data:: $.data,
            items:: neighborItems($),
            groups:: neighborGroups($),
            columns:: std.get(std.get($, 'list', {}), 'columns', 1),
            stacked:: std.get(std.get($, 'resource', {}), 'stacked', false),
          },
        },
      };

      local actionView = baseView {
        _view+:: {
          fragment: c.action {
            evaluationId:: std.get($, '_evaluationId', ''),
            evaluatedAt:: std.get($, '_evaluatedAt', ''),
            summary:: std.get($, '_summary', ''),
            paramSpecs:: std.get($, '_paramSpecs', []),
            params:: std.get($, '_params', {}),
            initialValues:: std.get($, '_paramInitialValues', {}),
            action:: std.get($, '_action', null),
          },
        },
      };

      local failureView = failure.withFailure {
        _view+:: {
          fragment: if $._failure != null then c.failure { failure:: $._failure } else super.fragment,
        },
      };

      local withNode = {
        view+: failureView,
        node: self.view + linkspecs.withLinkSpecs,
      };

      {
        default: { view: listView } + withNode,
        list: { view: listView, component: c.list } + withNode,
        table: { view: tableView, component: c.table } + withNode,
        tree: { view: treeView, component: c.tree } + withNode,
        yaml: { view: yamlView, component: c.yaml } + withNode,
        resource: { view: resourceView, component: c.resource } + withNode,
        action: { view: actionView, component: c.action } + withNode,
        failure: { view: failureView, component: c.failure },
        page: { component: c.page },
        breadcrumbs: { component: c.breadcrumbs },
      };

    function(telemetry)
      ui.resource.node {
        local n = self,
        response:: telemetry.fetch(n.type, n.datasource, n.id),
        data: n.response.record,
      };
  local nodesDashboardLib =
    local a =
      local c = {
        chart: {
          local c = self,
          option:: error 'Chart requires option',
          links:: {},
          width:: '100%',
          height:: '400px',
          darkTheme:: {
            color: ['#4c657e', '#856350', '#677d67', '#78607b', '#44756f', '#84734c', '#546a78', '#774b4b'],
            backgroundColor: 'transparent',
            textStyle: { color: '#ccc' },
            title: { textStyle: { color: '#ccc' }, subtextStyle: { color: '#999' } },
            legend: { textStyle: { color: '#ccc' } },
            tooltip: { backgroundColor: '#333', borderColor: '#555', textStyle: { color: '#ccc' } },
            grid: { borderColor: '#444' },
            categoryAxis: {
              axisLine: { lineStyle: { color: '#666' } },
              axisLabel: { color: '#ccc' },
              splitLine: { lineStyle: { color: ['#333'] } },
            },
            valueAxis: {
              axisLine: { lineStyle: { color: '#666' } },
              axisLabel: { color: '#ccc' },
              splitLine: { lineStyle: { color: ['#333'] } },
            },
            pie: {
              itemStyle: { borderColor: 'transparent' },
              label: { color: '#ccc', textBorderColor: 'transparent', textBorderWidth: 0 },
              labelLine: { lineStyle: { color: '#666' } },
            },
          },
          local payload = {
            option: { animation: false, backgroundColor: 'transparent' } + c.option,
            theme: c.darkTheme,
            links: c.links,
          },
          local configJson = std.strReplace(std.manifestJsonMinified(payload), '<', '\\u003c'),
          html: [
            {
              element: 'echarts-chart',
              attributes: { style: 'display: block; box-sizing: border-box; width: %s; height: %s;' % [c.width, c.height] },
              children: [
                {
                  element: 'script',
                  attributes: { type: 'application/json', class: 'echarts-config' },
                  children: [{ html: configJson }],
                },
              ],
            },
          ],
        },
        dashboard:
          local chart = {
            local c = self,
            option:: error 'Chart requires option',
            links:: {},
            width:: '100%',
            height:: '400px',
            darkTheme:: {
              color: ['#4c657e', '#856350', '#677d67', '#78607b', '#44756f', '#84734c', '#546a78', '#774b4b'],
              backgroundColor: 'transparent',
              textStyle: { color: '#ccc' },
              title: { textStyle: { color: '#ccc' }, subtextStyle: { color: '#999' } },
              legend: { textStyle: { color: '#ccc' } },
              tooltip: { backgroundColor: '#333', borderColor: '#555', textStyle: { color: '#ccc' } },
              grid: { borderColor: '#444' },
              categoryAxis: {
                axisLine: { lineStyle: { color: '#666' } },
                axisLabel: { color: '#ccc' },
                splitLine: { lineStyle: { color: ['#333'] } },
              },
              valueAxis: {
                axisLine: { lineStyle: { color: '#666' } },
                axisLabel: { color: '#ccc' },
                splitLine: { lineStyle: { color: ['#333'] } },
              },
              pie: {
                itemStyle: { borderColor: 'transparent' },
                label: { color: '#ccc', textBorderColor: 'transparent', textBorderWidth: 0 },
                labelLine: { lineStyle: { color: '#666' } },
              },
            },
            local payload = {
              option: { animation: false, backgroundColor: 'transparent' } + c.option,
              theme: c.darkTheme,
              links: c.links,
            },
            local configJson = std.strReplace(std.manifestJsonMinified(payload), '<', '\\u003c'),
            html: [
              {
                element: 'echarts-chart',
                attributes: { style: 'display: block; box-sizing: border-box; width: %s; height: %s;' % [c.width, c.height] },
                children: [
                  {
                    element: 'script',
                    attributes: { type: 'application/json', class: 'echarts-config' },
                    children: [{ html: configJson }],
                  },
                ],
              },
            ],
          };

          local style = |||
            @scope (.dashboard) {
              :scope {
                display: flex;
                width: 100%;
                box-sizing: border-box;
                gap: 1em;
              }
              .dashboard-branch {
                display: flex;
                box-sizing: border-box;
                min-width: 0;
                min-height: 0;
                gap: 1em;
              }
              .dashboard-panel {
                display: flex;
                box-sizing: border-box;
                min-width: 0;
                min-height: 0;
              }
            }
          |||;

          local direction(node) = if node.type == 'row' then 'row' else 'column';

          local layoutNode = {
            local c = self,
            node:: error 'LayoutNode requires node',
            html::
              if c.node.type == 'panel' then
                {
                  element: 'div',
                  attributes: { class: 'dashboard-panel', style: 'flex: %s 1 0%%;' % [c.node.flex] },
                  children: [
                    chart {
                      option:: c.node.chart.option,
                      links:: c.node.chart.links,
                      width:: '100%',
                      height:: '100%',
                    },
                  ],
                }
              else
                {
                  element: 'div',
                  attributes: {
                    class: 'dashboard-branch',
                    style: 'flex: %s 1 0%%; flex-direction: %s;' % [c.node.flex, direction(c.node)],
                  },
                  children: [
                    (layoutNode { node:: c.node.children[i] }).html
                    for i in std.range(0, std.length(c.node.children) - 1)
                  ],
                },
          };

          {
            local c = self,
            layout:: error 'Dashboard requires layout',
            height:: '600px',
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: {
                  class: 'dashboard',
                  style: 'flex-direction: %s; height: %s;' % [direction(c.layout), c.height],
                },
                children: [
                  (layoutNode { node:: c.layout.children[i] }).html
                  for i in std.range(0, std.length(c.layout.children) - 1)
                ],
              },
            ],
          },
        panel:
          local style = |||
            .deck:has(> .panel) {
              display: flex;
              align-items: stretch;
            }
            @scope (.panel) {
              :scope {
                display: block;
                width: 100%;
                box-sizing: border-box;
                padding: 0.25em;
              }
            }
          |||;

          {
            local c = self,
            child:: error 'Panel requires a child',
            html: [
              { element: 'style', children: [style] },
              {
                element: 'div',
                attributes: { class: 'card panel' },
                children: [c.child],
              },
            ],
          },
      };
      local a =
        local failure =
          local isFailure(value) = std.isObject(value) && std.objectHas(value, '_failure');

          {
            isFailure: isFailure,
            withFailure: {
              _failure:: if isFailure(std.get(self, 'response')) then self.response._failure else null,
            },
          };
        local linkspecs =
          local url(u) = std.native('invoke:url')('format', [u]);

          local walk(current, remaining) =
            if std.length(remaining) == 0 then
              if std.type(current) == 'array' then current else [current]
            else
              local next =
                if std.type(current) == 'object' then std.get(current, remaining[0], null)
                else null;
              if next == null then []
              else if std.type(next) == 'array' then
                std.flatMap(function(item) walk(item, remaining[1:]), next)
              else
                walk(next, remaining[1:]);

          local itemPath(item, path) =
            std.foldl(
              function(acc, seg) if std.type(acc) == 'object' then std.get(acc, seg, null) else null,
              path,
              item
            );

          local keyLabels(keySegs, item) = [
            if std.objectHas(seg, 'const') then seg.const else std.toString(itemPath(item, seg.path))
            for seg in keySegs
          ];

          local nestEntries(entries, depth) =
            local nestGroup(group) =
              local ending = [e for e in group if std.length(e.labels) == depth + 1];
              local deeper = [e for e in group if std.length(e.labels) > depth + 1];
              if std.length(deeper) == 0 then ending[std.length(ending) - 1].value
              else if std.length(ending) == 0 then nestEntries(deeper, depth + 1)
              else ending[std.length(ending) - 1].value + nestEntries(deeper, depth + 1);
            local sorted = std.sort(entries, function(e) e.labels[depth]);
            local n = std.length(sorted);
            local starts = [i for i in std.range(0, n - 1) if i == 0 || sorted[i].labels[depth] != sorted[i - 1].labels[depth]];
            local bounds = starts + [n];
            {
              [sorted[bounds[j]].labels[depth]]: nestGroup(sorted[bounds[j]:bounds[j + 1]])
              for j in std.range(0, std.length(starts) - 1)
            };

          local splitPrefix(valueSegs) =
            if std.length(valueSegs) == 0 then { prefix: [], suffix: [] }
            else if std.objectHas(valueSegs[0], 'param') || std.objectHas(valueSegs[0], 'path') then { prefix: [], suffix: valueSegs }
            else
              local rest = splitPrefix(valueSegs[1:]);
              { prefix: [valueSegs[0]] + rest.prefix, suffix: rest.suffix };

          local originValue(node, name) =
            if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else node[name];

          local resolveBase(root, node, prefixSegs) =
            std.foldl(
              function(acc, seg)
                if std.objectHas(seg, 'const') then acc[seg.const]
                else acc[seg.origin](std.toString(originValue(node, seg.origin))),
              prefixSegs,
              root
            );

          local resolveKey(spec, item) =
            if std.type(spec) == 'string' then spec
            else
              local raw = itemPath(item, spec.path);
              if std.objectHas(spec, 'transform') then spec.transform(raw) else raw;

          local resolveFromBase(base, item, suffixSegs) =
            std.foldl(
              function(acc, seg)
                if std.objectHas(seg, 'param') then
                  acc[resolveKey(seg.param, item)](std.toString(itemPath(item, seg.path)))
                else if std.objectHas(seg, 'const') then
                  acc[seg.const]
                else
                  acc[resolveKey(seg, item)],
              suffixSegs,
              base
            );

          local resolvable(item, valueSegs) =
            std.all(
              [itemPath(item, seg.path) != null for seg in valueSegs if std.objectHas(seg, 'path')] +
              [
                itemPath(item, seg.param.path) != null
                for seg in valueSegs
                if std.objectHas(seg, 'param') && std.type(seg.param) == 'object'
              ]
            );

          local resolveLiteralSegment(node, item, seg) =
            if std.objectHas(seg, 'const') then seg.const
            else if std.objectHas(seg, 'origin') then std.toString(originValue(node, seg.origin))
            else resolveKey(seg, item);

          local resolveLiteralSegments(node, item, segs) =
            std.foldl(function(acc, seg) acc + resolveLiteralSegment(node, item, seg), segs, '');

          local resolveUrl(node, item, literal) =
            local query = std.get(literal, 'query', {});
            url({
              scheme: std.get(literal, 'scheme', null),
              host: resolveLiteralSegments(node, item, std.get(literal, 'host', [])),
              path: [resolveLiteralSegment(node, item, seg) for seg in std.get(literal, 'path', [])],
              params: { [k]: resolveLiteralSegments(node, item, query[k]) for k in std.objectFields(query) },
            });

          local urlSegments(literal) =
            std.get(literal, 'host', []) + std.get(literal, 'path', [])
            + std.flattenArrays([literal.query[k] for k in std.objectFields(std.get(literal, 'query', {}))]);

          local specEntries(node, spec, root) =
            if std.type(spec.value) == 'object' then
              local segs = urlSegments(spec.value);
              [
                if resolvable(item, segs)
                then { labels: keyLabels(spec.keys, item), value: resolveUrl(node, item, spec.value) }
                else null
                for item in walk(node.data, spec.at)
              ]
            else
              local split = splitPrefix(spec.value);
              local base = resolveBase(root, node, split.prefix);
              [
                if resolvable(item, spec.value)
                then { labels: keyLabels(spec.keys, item), value: resolveFromBase(base, item, split.suffix) }
                else null
                for item in walk(node.data, spec.at)
              ];

          local linksFromEntries(entriesPerSpec) =
            local entries = [e for entries in entriesPerSpec for e in entries if e != null];
            if std.length(entries) == 0 then {} else nestEntries(entries, 0);

          local buildLinks(node, specs, root=import 'root') =
            linksFromEntries([specEntries(node, spec, root) for spec in specs]);

          local rowLinksFor(node, specs, at) =
            local matches = [i for i in std.range(0, std.length(specs) - 1) if specs[i].at == at];
            if std.length(matches) == 0 then []
            else
              local entries =
                if std.objectHasAll(node, '_linkEntries') then node._linkEntries[matches[0]]
                else specEntries(node, specs[matches[0]], import 'root');
              [if e == null then null else e.value for e in entries];

          {
            buildLinks: buildLinks,
            rowLinksFor: rowLinksFor,
            withLinkSpecs: {
              linkSpecs:: [],
              _linkEntries:: [specEntries(self, spec, import 'root') for spec in self.linkSpecs],
              links: linksFromEntries(self._linkEntries),
            },
          };
        local c = {
          list:
            local style = |||
              @scope (.list) {
                :scope {
                  font-family: monospace;
                  display: inline-flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
                a {
                  color: var(--primary-color);
                  border-radius: 0.5em;
                }
                a:hover {
                  text-decoration: none;
                }
                a:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                ul {
                  list-style: none;
                  margin: 0;
                  padding: 0;
                }
                :scope.columns {
                  flex-direction: row;
                  flex-wrap: wrap;
                  align-items: flex-start;
                }
                .list-column {
                  display: flex;
                  flex-direction: column;
                  gap: 0.25em;
                }
              }
            |||;

            local itemList = {
              local c = self,
              items:: error 'ItemList requires items',
              html: {
                element: 'ul',
                children: [
                  {
                    element: 'li',
                    children: [{
                      element: 'a',
                      attributes: { href: item.link } + (
                        if std.get(item, 'external', false)
                        then { target: '_blank', rel: 'noopener noreferrer' }
                        else {}
                      ),
                      children: [item.text],
                    }],
                  }
                  for item in c.items
                ],
              },
            };

            local card = {
              local c = self,
              title:: null,
              items:: error 'Card requires items',
              lines:: std.length(c.items) + (if c.title == null then 0 else 1),
              html: {
                element: 'nav',
                attributes: { class: 'card' },
                children:
                  (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                  + [itemList { items:: c.items }],
              },
            };

            local column = {
              local c = self,
              cards:: error 'Column requires cards',
              html: {
                element: 'div',
                attributes: { class: 'list-column' },
                children: [card.html for card in c.cards],
              },
            };

            local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

            local distribute(cards, count) =
              local target = lineCount(cards) / count;
              std.foldl(
                function(columns, card)
                  local last = columns[std.length(columns) - 1];
                  if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                  then columns + [[card]]
                  else columns[:std.length(columns) - 1] + [last + [card]],
                cards,
                [[]]
              );

            {
              local c = self,
              items:: error 'List requires items',
              groups:: [],
              columns:: 1,
              style:: '',
              local cards =
                (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
                + [card { title:: group.title, items:: group.items } for group in c.groups],
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'aside',
                  attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                  children:
                    if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                    else [card.html for card in cards],
                },
              ],
            },
          table:
            local style = |||
              @scope (.table-card) {
                :scope.card {
                  padding: 0.25em;
                }
                :scope {
                  display: inline-flex;
                  flex-direction: column;
                  align-items: flex-start;
                  gap: 0.5em;
                }
              }
              @scope (.table) {
                :scope {
                  border-collapse: separate;
                  border-spacing: 0;
                  font-family: monospace;
                }
                th {
                  color: var(--primary-color);
                  font-weight: bold;
                  padding: 0.3em 0.4em;
                  cursor: pointer;
                  user-select: none;
                  white-space: nowrap;
                }
                th:hover {
                  text-decoration: underline;
                }
                th.sort-asc::after {
                  content: ' ↑';
                }
                th.sort-desc::after {
                  content: ' ↓';
                }
                td {
                  padding: 0;
                  border-top: 2px solid transparent;
                  border-bottom: 2px solid transparent;
                }
                td:first-child {
                  border-left: 2px solid transparent;
                }
                td:last-child {
                  border-right: 2px solid transparent;
                }
                td > * {
                  display: block;
                  box-sizing: border-box;
                  height: 100%;
                  padding: 0.3em 0.4em;
                }
                td > a {
                  text-decoration: none;
                  color: var(--on-background-color);
                }
                tbody tr:has(a):hover {
                  background-color: var(--container-low-color);
                }
                tbody tr:has(a:focus) td {
                  background-color: var(--container-low-color);
                  border-color: var(--primary-color);
                }
                tbody tr:has(a:focus) td:first-child {
                  border-radius: 0.8em 0 0 0.8em;
                }
                tbody tr:has(a:focus) td:last-child {
                  border-radius: 0 0.8em 0.8em 0;
                }
                td > a:focus {
                  outline: none;
                }
                td.empty {
                  text-align: center;
                  opacity: 0.6;
                }
              }
              @scope (.table-pagination) {
                :scope {
                  display: flex;
                  align-items: stretch;
                  width: fit-content;
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  overflow: hidden;
                  background: var(--container-low-color);
                  font-family: monospace;
                }
                a, span.disabled {
                  display: flex;
                  align-items: center;
                  justify-content: center;
                  line-height: 1;
                  width: 2.6rem;
                  height: 2.6rem;
                  font-size: 1.4em;
                  border-right: 1px solid var(--border-color);
                  text-decoration: none;
                  color: var(--on-background-color);
                }
                a:last-child, span.disabled:last-child {
                  border-right: none;
                }
                a:hover {
                  background-color: var(--background-color);
                }
                span.disabled {
                  opacity: 0.4;
                }
              }
            |||;

            local sortScript = |||
              (function () {
                if (window.__tableSortBound) return;
                window.__tableSortBound = true;

                var observer = null;

                function headers(table) {
                  return Array.prototype.slice.call(table.querySelectorAll('thead th'));
                }

                function cellText(row, i) {
                  var td = row.children[i];
                  return td ? td.textContent.trim() : '';
                }

                function compare(a, b) {
                  var na = Number(a);
                  var nb = Number(b);
                  if (a !== '' && b !== '' && !isNaN(na) && !isNaN(nb)) return na - nb;
                  return a.localeCompare(b);
                }

                function apply(table) {
                  var ths = headers(table);
                  ths.forEach(function (th) { th.classList.remove('sort-asc', 'sort-desc'); });
                  var tbody = table.querySelector('tbody');
                  if (!tbody || tbody.querySelector('td.empty')) return;
                  var rows = Array.prototype.slice.call(tbody.querySelectorAll('tr'));
                  rows.forEach(function (r, idx) { if (r.dataset.order === undefined) r.dataset.order = String(idx); });
                  var key = window.hashParams.get('sort');
                  var desc = window.hashParams.get('dir') === 'desc';
                  var i = -1;
                  ths.forEach(function (th, idx) { if (th.dataset.col === key) i = idx; });
                  if (i >= 0) ths[i].classList.add(desc ? 'sort-desc' : 'sort-asc');
                  rows.sort(function (a, b) {
                    if (i < 0) return Number(a.dataset.order) - Number(b.dataset.order);
                    var r = compare(cellText(a, i), cellText(b, i));
                    return desc ? -r : r;
                  });
                  rows.forEach(function (r) { tbody.appendChild(r); });
                }

                function applyAll() {
                  if (observer) observer.disconnect();
                  document.querySelectorAll('table.table').forEach(apply);
                  if (observer) {
                    var target = document.getElementById('node') || document.body;
                    if (target) observer.observe(target, { childList: true, subtree: true });
                  }
                }

                document.addEventListener('click', function (e) {
                  var th = e.target.closest ? e.target.closest('th') : null;
                  if (!th || !th.dataset.col) return;
                  var table = th.closest('table.table');
                  if (!table) return;
                  var key = th.dataset.col;
                  var curKey = window.hashParams.get('sort');
                  var curDesc = window.hashParams.get('dir') === 'desc';
                  if (curKey !== key) {
                    window.hashParams.set('sort', key);
                    window.hashParams.remove('dir');
                  } else if (!curDesc) {
                    window.hashParams.set('dir', 'desc');
                  } else {
                    window.hashParams.remove('sort');
                    window.hashParams.remove('dir');
                  }
                  applyAll();
                });

                function init() {
                  observer = new MutationObserver(applyAll);
                  applyAll();
                }

                if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
                else init();
              })();
            |||;

            local slug(label) = std.asciiLower(std.strReplace(std.toString(label), ' ', '-'));

            local cellText(item, col) =
              local val = std.get(item, col.key, null);
              if val == null then '' else std.toString(val);

            local rowHref(target) =
              if std.type(target) == 'object' && std.objectHasAll(target, '_queryPath')
              then target._queryPath
              else null;

            local cell = {
              local c = self,
              item:: error 'Cell requires item',
              col:: error 'Cell requires col',
              href:: null,
              first:: true,
              local text = cellText(c.item, c.col),
              html:
                if c.href == null then
                  { element: 'span', children: [text] }
                else
                  { element: 'a', attributes: { href: c.href } + (if c.first then {} else { tabindex: '-1' }), children: [text] },
            };

            local emptyRow = {
              local c = self,
              columnCount:: error 'EmptyRow requires columnCount',
              html: {
                element: 'tr',
                children: [{
                  element: 'td',
                  attributes: { class: 'empty', colspan: std.max(1, c.columnCount) },
                  children: [{ element: 'span', children: ['No items'] }],
                }],
              },
            };

            local navLink = {
              local c = self,
              icon:: error 'NavLink requires icon',
              title:: error 'NavLink requires title',
              href:: null,
              html:
                if c.href == null then
                  { element: 'span', attributes: { class: 'disabled', title: c.title }, children: [c.icon] }
                else
                  { element: 'a', attributes: { href: c.href, title: c.title }, children: [c.icon] },
            };

            local paginationDirections = [
              { key: 'first', icon: '«', title: 'First page' },
              { key: 'prev', icon: '‹', title: 'Previous page' },
              { key: 'next', icon: '›', title: 'Next page' },
              { key: 'last', icon: '»', title: 'Last page' },
            ];

            local paginationNav = {
              local c = self,
              pagination:: null,
              local links = if c.pagination == null then {} else c.pagination,
              visible:: std.length(std.objectFields(links)) > 0,
              html: {
                element: 'div',
                attributes: { class: 'table-pagination' },
                children: [
                  local target = std.get(links, dir.key, null);
                  (navLink {
                     icon:: dir.icon,
                     title:: dir.title,
                     href:: if target == null then null else target._queryPath,
                   }).html
                  for dir in paginationDirections
                ],
              },
            };

            {
              local c = self,
              items:: error 'Table requires items',
              columns:: [],
              rowLinks:: [],
              pagination:: null,
              params:: null,
              local rows = if std.isArray(c.items) then c.items else [],
              local nav = paginationNav { pagination:: c.pagination },
              html: [
                { element: 'style', children: [style] },
              ] + (if c.params != null && c.params.visible then [c.params] else []) + [
                {
                  element: 'div',
                  attributes: { class: 'card table-card' },
                  children: [
                    {
                      element: 'table',
                      attributes: { class: 'table' },
                      children: [
                        {
                          element: 'thead',
                          children: [{
                            element: 'tr',
                            children: [
                              { element: 'th', attributes: { 'data-col': slug(col.label) }, children: [col.label] }
                              for col in c.columns
                            ],
                          }],
                        },
                        {
                          element: 'tbody',
                          children:
                            if std.length(rows) == 0 then [emptyRow { columnCount:: std.length(c.columns) }]
                            else [
                              local item = rows[r];
                              local href = rowHref(if r < std.length(c.rowLinks) then c.rowLinks[r] else null);
                              {
                                element: 'tr',
                                children: [
                                  { element: 'td', children: [cell { item:: item, col:: c.columns[i], href:: href, first:: i == 0 }] }
                                  for i in std.range(0, std.length(c.columns) - 1)
                                ],
                              }
                              for r in std.range(0, std.length(rows) - 1)
                            ],
                        },
                      ],
                    },
                  ] + (if nav.visible then [nav.html] else []),
                },
                { element: 'script', children: [{ html: sortScript }] },
              ],
            },
          tree:
            local style = |||
              @scope (.tree) {
                :scope {
                  font-family: monospace;
                  display: block;
                  overflow-x: auto;
                  line-height: 1.3;
                }
                ul {
                  list-style: none;
                  margin: 0;
                  padding: 0;
                }
                li {
                  white-space: pre;
                }
                a {
                  color: var(--primary-color);
                }
                a:hover {
                  text-decoration: none;
                }
                .prefix {
                  opacity: 0.4;
                  user-select: none;
                }
                .detail {
                  opacity: 0.55;
                  margin-left: 0.75em;
                  font-size: 0.85em;
                }
              }
            |||;

            local link = {
              local c = self,
              node:: error 'Link requires a node',
              html: {
                element: 'a',
                attributes: { href: c.node.link },
                children: [c.node.text],
              },
            };

            local rowsOf(nodes, indent, root) = std.flatMap(
              function(i)
                local node = nodes[i];
                local last = i == std.length(nodes) - 1;
                [{
                  node: node,
                  prefix: if root then '' else indent + (if last then '╰─ ' else '├─ '),
                }] + rowsOf(
                  std.get(node, 'children', []),
                  if root then '' else indent + (if last then '   ' else '│  '),
                  false,
                ),
              std.range(0, std.length(nodes) - 1)
            );

            local row = {
              local c = self,
              prefix:: error 'Row requires a prefix',
              item:: error 'Row requires an item',
              html: {
                element: 'li',
                children: [
                  { element: 'span', attributes: { class: 'prefix' }, children: [c.prefix] },
                  c.item,
                ],
              },
            };

            local rowList = {
              local c = self,
              rows:: error 'RowList requires rows',
              item:: error 'RowList requires an item',
              html: {
                element: 'ul',
                children: [
                  row { prefix:: r.prefix, item:: c.item { node:: r.node } }
                  for r in c.rows
                ],
              },
            };

            {
              local c = self,
              nodes:: error 'Tree requires nodes',
              item:: link,
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'section',
                  attributes: { class: 'tree card' },
                  children: [rowList { rows:: rowsOf(c.nodes, '', true), item:: c.item }],
                },
              ],
            },
          yaml:
            local yaml = {
              local c = self,

              indent(depth)::
                std.join('', std.makeArray(depth * 2, function(_) ' ')),

              scalar(v)::
                if std.type(v) == 'null' then 'null'
                else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
                else if std.type(v) == 'object' then '{}'
                else if std.type(v) == 'array' then '[]'
                else '%s' % v,

              at(links, k)::
                if std.isObject(links) && std.isString(k) then std.get(links, k, null)
                else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
                else null,

              href(target)::
                if std.isString(target) then target
                else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
                else null,

              link(target, children, style)::
                local href = c.href(target);
                if href == null then { element: 'span', attributes: { style: style }, children: children }
                else { element: 'a', attributes: { href: href, style: style }, children: children },

              key(k, target)::
                c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

              value(v, target)::
                if c.href(target) == null then c.scalar(v)
                else c.link(target, [c.scalar(v)], 'color: inherit'),

              isMultiline(v)::
                std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

              leaf:: {
                local l = self,
                prefix:: [],
                data:: error 'leaf requires data',
                target:: null,
                depth:: 0,
                html:
                  if !c.isMultiline(l.data) then
                    [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                  else
                    local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                    local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                    local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                    [{ element: 'div', children: l.prefix + [indicator] }] + [
                      { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                      for line in lines
                    ],
              },

              isLeaf(value)::
                !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

              mapLeaves(value, fn, path=[])::
                if c.isLeaf(value) then fn(path, value)
                else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
                else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

              row(key, value, links, depth, bullet)::
                if !c.isLeaf(value) then
                  [{ element: 'div', children: [
                    c.indent(depth),
                    bullet,
                    c.key(key, null),
                    ':',
                  ] }] + c.children(value, links, depth + 1)
                else
                  (c.leaf {
                     prefix:: [
                       c.indent(depth),
                       bullet,
                       c.key(key, c.at(links, 'key')),
                       ': ',
                     ],
                     data:: value,
                     target:: c.at(links, 'value'),
                     depth:: depth,
                   }).html,

              children(value, links, depth)::
                if std.type(value) == 'object' then
                  std.flatMap(
                    function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                    std.objectKeysValues(value)
                  )
                else
                  std.flatMap(
                    function(i)
                      local item = value[i];
                      local itemLinks = c.at(links, i);
                      if std.type(item) == 'object' then
                        local kvs = std.objectKeysValues(item);
                        c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                        std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                      else
                        (c.leaf {
                           prefix:: [c.indent(depth), '- '],
                           data:: item,
                           target:: c.at(itemLinks, 'value'),
                           depth:: depth,
                         }).html,
                    std.range(0, std.length(value) - 1)
                  ),
            };

            local style = |||
              .yaml {
                white-space: pre-wrap;
                word-break: break-all;
              }
              .yaml a {
                text-decoration: none;
              }
              .yaml a:hover {
                text-decoration: underline;
              }
            |||;

            {
              local c = self,
              data:: error 'Yaml requires data',
              embeddedLinks:: null,
              mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
              html: [
                { element: 'style', children: [style] },
                { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
              ],
            },
          page:
            local pageStyle = |||
              * {
                margin: 0;
                padding: 0;
              }
              :root {
                color-scheme: light dark;
                --primary-color: light-dark(#0451a5, #569cd6);
                --error-color: light-dark(#c62828, #f48771);
                --on-background-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 12%, black),
                  color-mix(in srgb, var(--primary-color) 12%, white)
                );
                --background-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 3%, white),
                  color-mix(in srgb, var(--primary-color) 8%, black)
                );
                --container-low-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 8%, white),
                  color-mix(in srgb, var(--primary-color) 15%, black)
                );
                --border-color: light-dark(
                  color-mix(in srgb, var(--primary-color) 20%, white),
                  color-mix(in srgb, var(--primary-color) 30%, black)
                );
              }
              body {
                background-color: var(--background-color);
                color: var(--on-background-color);
                padding: 0.5em;
              }
              .card {
                display: inline-block;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.75em;
              }
              .deck {
                display: contents;
              }
              .deck:has(.breadcrumbs),
              .deck:has(.card ~ .card),
              .deck:has(.list):has(.yaml) {
                display: inline-flex;
                flex-direction: column;
                align-items: flex-start;
                gap: 0.25em;
                border: 1px solid var(--border-color);
                border-radius: 0.5em;
                padding: 0.25em;
              }
            |||;

            local hashScript = |||
              (function () {
                if (window.hashParams) return;

                function read() {
                  return new URLSearchParams(window.location.hash.slice(1));
                }

                function serialize(p) {
                  var parts = [];
                  p.forEach(function (value, key) {
                    parts.push(value === '' ? encodeURIComponent(key) : encodeURIComponent(key) + '=' + encodeURIComponent(value));
                  });
                  return parts.join('&');
                }

                function write(p) {
                  var s = serialize(p);
                  var base = window.location.pathname + window.location.search;
                  history.replaceState(null, '', s ? base + '#' + s : base);
                }

                window.hashParams = {
                  get: function (key) {
                    return read().get(key);
                  },
                  has: function (key) {
                    return read().has(key);
                  },
                  set: function (key, value) {
                    var p = read();
                    if (value === null || value === undefined) p.delete(key);
                    else p.set(key, value);
                    write(p);
                  },
                  remove: function (key) {
                    this.set(key, null);
                  },
                };
              })();
            |||;
            local navScript = |||
              (function () {
                if (typeof HTMLElement === 'undefined') return;

                var GROUPS = [
                  { key: 'breadcrumbs', title: 'breadcrumbs' },
                  { key: 'links', title: 'links' },
                  { key: 'table', title: 'table' },
                ];

                function scrapeItems() {
                  var items = [];
                  document.querySelectorAll('.breadcrumbs a[href]').forEach(function (a) {
                    var text = a.textContent.trim();
                    if (text) items.push({ text: text, link: a.href, group: 'breadcrumbs' });
                  });
                  document.querySelectorAll('.list a[href]').forEach(function (a) {
                    var text = a.textContent.trim();
                    if (text) items.push({ text: text, link: a.href, group: 'links' });
                  });
                  document.querySelectorAll('.table tbody tr').forEach(function (tr) {
                    var a = tr.querySelector('a[href]');
                    if (!a) return;
                    var text = Array.prototype.map
                      .call(tr.querySelectorAll('td'), function (td) { return td.textContent.trim(); })
                      .filter(Boolean)
                      .join('  ');
                    if (text) items.push({ text: text, link: a.href, group: 'table' });
                  });
                  return items;
                }

                function isBoundary(ch) {
                  return ch === undefined || /[\s_\/\-.]/.test(ch);
                }

                function fuzzyScore(query, text) {
                  if (!query) return 0;
                  var q = query.toLowerCase();
                  var t = text.toLowerCase();
                  var score = 0;
                  var qi = 0;
                  var prev = -2;
                  for (var ti = 0; ti < t.length && qi < q.length; ti++) {
                    if (t[ti] === q[qi]) {
                      score += ti === prev + 1 ? 3 : 1;
                      if (isBoundary(t[ti - 1])) score += 2;
                      prev = ti;
                      qi++;
                    }
                  }
                  return qi === q.length ? score : -1;
                }

                function rank(query, items) {
                  if (!query) return items.slice();
                  var scored = [];
                  for (var i = 0; i < items.length; i++) {
                    var s = fuzzyScore(query, items[i].text);
                    if (s >= 0) scored.push({ item: items[i], score: s, index: i });
                  }
                  scored.sort(function (a, b) { return b.score - a.score || a.index - b.index; });
                  return scored.map(function (e) { return e.item; });
                }

                var template = `
                  <style>
                    :host { font-family: monospace; }
                    dialog {
                      border: 1px solid var(--border-color);
                      border-radius: 0.5em;
                      background: var(--background-color);
                      color: var(--on-background-color);
                      padding: 0;
                      width: min(90vw, 42em);
                      margin-top: 12vh;
                      box-shadow: 0 0.5em 2em rgba(0, 0, 0, 0.35);
                    }
                    dialog::backdrop { background: rgba(0, 0, 0, 0.4); }
                    input {
                      width: 100%;
                      box-sizing: border-box;
                      font: inherit;
                      padding: 0.6em 0.75em;
                      border: none;
                      border-bottom: 1px solid var(--border-color);
                      background: transparent;
                      color: inherit;
                      outline: none;
                    }
                    ul { list-style: none; margin: 0; padding: 0.25em; max-height: 50vh; overflow-y: auto; }
                    li {
                      padding: 0.35em 0.5em;
                      border-radius: 0.25em;
                      cursor: pointer;
                      white-space: nowrap;
                      overflow: hidden;
                      text-overflow: ellipsis;
                    }
                    li.selected { background: var(--container-low-color); }
                    li.empty { opacity: 0.6; cursor: default; }
                    li.group {
                      cursor: default;
                      padding: 0.5em 0.5em 0.15em;
                      opacity: 0.5;
                      font-size: 0.85em;
                      text-transform: uppercase;
                      letter-spacing: 0.05em;
                    }
                    li.group:first-child { padding-top: 0.15em; }
                  </style>
                  <dialog part="modal">
                    <input type="text" autocomplete="off" spellcheck="false" placeholder="Jump to…" />
                    <ul></ul>
                  </dialog>
                `;

                class QuickNav extends HTMLElement {
                  connectedCallback() {
                    if (!this.shadowRoot) this.attachShadow({ mode: 'open' });
                    this.shadowRoot.innerHTML = template;
                    this.modal = this.shadowRoot.querySelector('dialog');
                    this.input = this.shadowRoot.querySelector('input');
                    this.results = this.shadowRoot.querySelector('ul');
                    this.items = [];
                    this.matches = [];
                    this.itemEls = [];
                    this.selected = 0;

                    this.input.addEventListener('input', function () {
                      this.selected = 0;
                      this.render();
                    }.bind(this));

                    this.modal.addEventListener('keydown', this.onKeydown.bind(this));
                    this.modal.addEventListener('click', function (e) {
                      if (e.target === this.modal) this.closeModal();
                    }.bind(this));
                    this.modal.addEventListener('close', function () {
                      window.hashParams.remove('quick-nav');
                    });

                    if (!window.__quickNavBound) {
                      window.__quickNavBound = true;
                      document.addEventListener('keydown', function (e) {
                        if (e.key !== '/' || e.metaKey || e.ctrlKey || e.altKey) return;
                        var el = document.activeElement;
                        while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
                        var tag = el && el.tagName;
                        if (tag === 'INPUT' || tag === 'TEXTAREA' || (el && el.isContentEditable)) return;
                        var nav = document.querySelector('quick-nav');
                        if (nav && !nav.isOpen()) {
                          e.preventDefault();
                          nav.openModal();
                        }
                      }, true);
                    }

                    if (window.hashParams.has('quick-nav')) {
                      requestAnimationFrame(function () { this.openModal(); }.bind(this));
                    }
                  }

                  isOpen() {
                    return !!(this.modal && this.modal.open);
                  }

                  openModal() {
                    this.items = scrapeItems();
                    this.input.value = '';
                    this.selected = 0;
                    this.render();
                    this.modal.showModal();
                    this.input.focus();
                    window.hashParams.set('quick-nav', '');
                  }

                  closeModal() {
                    if (this.modal.open) this.modal.close();
                  }

                  onKeydown(e) {
                    if (e.key === 'ArrowDown') {
                      e.preventDefault();
                      this.move(1);
                    } else if (e.key === 'ArrowUp') {
                      e.preventDefault();
                      this.move(-1);
                    } else if (e.key === 'Enter') {
                      e.preventDefault();
                      this.choose(e.shiftKey);
                    }
                  }

                  move(delta) {
                    if (this.matches.length === 0) return;
                    this.selected = (this.selected + delta + this.matches.length) % this.matches.length;
                    this.highlight();
                  }

                  choose(keepOpen) {
                    var match = this.matches[this.selected];
                    if (!match) return;
                    window.hashParams.remove('quick-nav');
                    var url = new URL(match.link, window.location.href);
                    url.hash = keepOpen ? 'quick-nav' : '';
                    window.location.href = url.toString();
                  }

                  highlight() {
                    for (var i = 0; i < this.itemEls.length; i++) {
                      var on = i === this.selected;
                      this.itemEls[i].classList.toggle('selected', on);
                      if (on) this.itemEls[i].scrollIntoView({ block: 'nearest' });
                    }
                  }

                  render() {
                    var self = this;
                    var ranked = rank(this.input.value.trim(), this.items);
                    this.results.innerHTML = '';
                    this.matches = [];
                    this.itemEls = [];

                    GROUPS.forEach(function (group) {
                      var groupItems = ranked.filter(function (m) { return m.group === group.key; });
                      if (groupItems.length === 0) return;
                      var header = document.createElement('li');
                      header.className = 'group';
                      header.textContent = group.title;
                      self.results.appendChild(header);
                      groupItems.forEach(function (match) {
                        var index = self.matches.length;
                        self.matches.push(match);
                        var li = document.createElement('li');
                        li.textContent = match.text;
                        if (index === self.selected) li.classList.add('selected');
                        li.addEventListener('mousemove', function () {
                          self.selected = index;
                          self.highlight();
                        });
                        li.addEventListener('click', function () {
                          self.selected = index;
                          self.choose();
                        });
                        self.results.appendChild(li);
                        self.itemEls.push(li);
                      });
                    });

                    if (this.matches.length === 0) {
                      var empty = document.createElement('li');
                      empty.className = 'empty';
                      empty.textContent = 'No matches';
                      this.results.appendChild(empty);
                    }
                  }
                }

                if (!customElements.get('quick-nav')) customElements.define('quick-nav', QuickNav);
              })();
            |||;

            {
              local c = self,
              fragment:: error 'HtmlPage requires a fragment',
              breadcrumbs:: { html: [] },
              html: [
                { doctype: 'html' },
                {
                  element: 'html',
                  children: [
                    {
                      element: 'head',
                      children: [
                        { element: 'style', children: [pageStyle] },
                        { element: 'script', children: [{ html: hashScript }] },
                      ],
                    },
                    {
                      element: 'body',
                      children: [
                        { element: 'div', attributes: { class: 'deck' }, children: [c.breadcrumbs, c.fragment] },
                        { element: 'quick-nav' },
                        { element: 'script', children: [{ html: navScript }] },
                      ],
                    },
                  ],
                },
              ],
            },
          resource:
            local list =
              local style = |||
                @scope (.list) {
                  :scope {
                    font-family: monospace;
                    display: inline-flex;
                    flex-direction: column;
                    gap: 0.25em;
                  }
                  a {
                    color: var(--primary-color);
                    border-radius: 0.5em;
                  }
                  a:hover {
                    text-decoration: none;
                  }
                  a:focus {
                    outline: 2px solid var(--primary-color);
                    outline-offset: 2px;
                  }
                  ul {
                    list-style: none;
                    margin: 0;
                    padding: 0;
                  }
                  :scope.columns {
                    flex-direction: row;
                    flex-wrap: wrap;
                    align-items: flex-start;
                  }
                  .list-column {
                    display: flex;
                    flex-direction: column;
                    gap: 0.25em;
                  }
                }
              |||;

              local itemList = {
                local c = self,
                items:: error 'ItemList requires items',
                html: {
                  element: 'ul',
                  children: [
                    {
                      element: 'li',
                      children: [{
                        element: 'a',
                        attributes: { href: item.link } + (
                          if std.get(item, 'external', false)
                          then { target: '_blank', rel: 'noopener noreferrer' }
                          else {}
                        ),
                        children: [item.text],
                      }],
                    }
                    for item in c.items
                  ],
                },
              };

              local card = {
                local c = self,
                title:: null,
                items:: error 'Card requires items',
                lines:: std.length(c.items) + (if c.title == null then 0 else 1),
                html: {
                  element: 'nav',
                  attributes: { class: 'card' },
                  children:
                    (if c.title == null then [] else [{ element: 'strong', children: [c.title] }])
                    + [itemList { items:: c.items }],
                },
              };

              local column = {
                local c = self,
                cards:: error 'Column requires cards',
                html: {
                  element: 'div',
                  attributes: { class: 'list-column' },
                  children: [card.html for card in c.cards],
                },
              };

              local lineCount(cards) = std.foldl(function(acc, card) acc + card.lines, cards, 0);

              local distribute(cards, count) =
                local target = lineCount(cards) / count;
                std.foldl(
                  function(columns, card)
                    local last = columns[std.length(columns) - 1];
                    if std.length(last) > 0 && std.length(columns) < count && lineCount(last) + card.lines / 2 > target
                    then columns + [[card]]
                    else columns[:std.length(columns) - 1] + [last + [card]],
                  cards,
                  [[]]
                );

              {
                local c = self,
                items:: error 'List requires items',
                groups:: [],
                columns:: 1,
                style:: '',
                local cards =
                  (if std.length(c.items) > 0 then [card { items:: c.items }] else [])
                  + [card { title:: group.title, items:: group.items } for group in c.groups],
                html: [
                  { element: 'style', children: [style] },
                  {
                    element: 'aside',
                    attributes: { class: if c.columns > 1 then 'list columns' else 'list' } + (if c.style != '' then { style: c.style } else {}),
                    children:
                      if c.columns > 1 then [column { cards:: cards }.html for cards in distribute(cards, c.columns)]
                      else [card.html for card in cards],
                  },
                ],
              };
            local yaml =
              local yaml = {
                local c = self,

                indent(depth)::
                  std.join('', std.makeArray(depth * 2, function(_) ' ')),

                scalar(v)::
                  if std.type(v) == 'null' then 'null'
                  else if std.type(v) == 'boolean' then (if v then 'true' else 'false')
                  else if std.type(v) == 'object' then '{}'
                  else if std.type(v) == 'array' then '[]'
                  else '%s' % v,

                at(links, k)::
                  if std.isObject(links) && std.isString(k) then std.get(links, k, null)
                  else if std.isArray(links) && std.isNumber(k) && k < std.length(links) then links[k]
                  else null,

                href(target)::
                  if std.isString(target) then target
                  else if std.isObject(target) && std.objectHasAll(target, '_queryPath') then target._queryPath
                  else null,

                link(target, children, style)::
                  local href = c.href(target);
                  if href == null then { element: 'span', attributes: { style: style }, children: children }
                  else { element: 'a', attributes: { href: href, style: style }, children: children },

                key(k, target)::
                  c.link(target, [k], 'color: var(--primary-color); font-weight: bold'),

                value(v, target)::
                  if c.href(target) == null then c.scalar(v)
                  else c.link(target, [c.scalar(v)], 'color: inherit'),

                isMultiline(v)::
                  std.isString(v) && std.length(std.findSubstr('\n', v)) > 0,

                leaf:: {
                  local l = self,
                  prefix:: [],
                  data:: error 'leaf requires data',
                  target:: null,
                  depth:: 0,
                  html:
                    if !c.isMultiline(l.data) then
                      [{ element: 'div', children: l.prefix + [c.value(l.data, l.target)] }]
                    else
                      local trailing = std.length(l.data) - std.length(std.rstripChars(l.data, '\n'));
                      local indicator = if trailing == 0 then '|-' else if trailing == 1 then '|' else '|+';
                      local lines = std.split(if trailing > 0 then std.substr(l.data, 0, std.length(l.data) - 1) else l.data, '\n');
                      [{ element: 'div', children: l.prefix + [indicator] }] + [
                        { element: 'div', children: [c.indent(l.depth + 1), c.value(line, l.target)] }
                        for line in lines
                      ],
                },

                isLeaf(value)::
                  !((std.type(value) == 'object' || std.type(value) == 'array') && std.length(value) > 0),

                mapLeaves(value, fn, path=[])::
                  if c.isLeaf(value) then fn(path, value)
                  else if std.isObject(value) then { [k]: c.mapLeaves(value[k], fn, path + [k]) for k in std.objectFields(value) }
                  else [c.mapLeaves(value[i], fn, path + [i]) for i in std.range(0, std.length(value) - 1)],

                row(key, value, links, depth, bullet)::
                  if !c.isLeaf(value) then
                    [{ element: 'div', children: [
                      c.indent(depth),
                      bullet,
                      c.key(key, null),
                      ':',
                    ] }] + c.children(value, links, depth + 1)
                  else
                    (c.leaf {
                       prefix:: [
                         c.indent(depth),
                         bullet,
                         c.key(key, c.at(links, 'key')),
                         ': ',
                       ],
                       data:: value,
                       target:: c.at(links, 'value'),
                       depth:: depth,
                     }).html,

                children(value, links, depth)::
                  if std.type(value) == 'object' then
                    std.flatMap(
                      function(kv) c.row(kv.key, kv.value, c.at(links, kv.key), depth, ''),
                      std.objectKeysValues(value)
                    )
                  else
                    std.flatMap(
                      function(i)
                        local item = value[i];
                        local itemLinks = c.at(links, i);
                        if std.type(item) == 'object' then
                          local kvs = std.objectKeysValues(item);
                          c.row(kvs[0].key, kvs[0].value, c.at(itemLinks, kvs[0].key), depth, '- ') +
                          std.flatMap(function(kv) c.row(kv.key, kv.value, c.at(itemLinks, kv.key), depth, '  '), kvs[1:])
                        else
                          (c.leaf {
                             prefix:: [c.indent(depth), '- '],
                             data:: item,
                             target:: c.at(itemLinks, 'value'),
                             depth:: depth,
                           }).html,
                      std.range(0, std.length(value) - 1)
                    ),
              };

              local style = |||
                .yaml {
                  white-space: pre-wrap;
                  word-break: break-all;
                }
                .yaml a {
                  text-decoration: none;
                }
                .yaml a:hover {
                  text-decoration: underline;
                }
              |||;

              {
                local c = self,
                data:: error 'Yaml requires data',
                embeddedLinks:: null,
                mapLeaves(value, fn):: yaml.mapLeaves(value, fn),
                html: [
                  { element: 'style', children: [style] },
                  { element: 'pre', attributes: { class: 'yaml card' }, children: yaml.children(c.data, c.embeddedLinks, 0) },
                ],
              };

            local style = |||
              .resource {
                display: flex;
                flex-wrap: wrap;
                align-items: flex-start;
                gap: 0.25em;
              }
              .resource > .yaml,
              .resource > .tree {
                flex: 1 1 0;
                min-width: 0;
              }
              .resource.stacked {
                flex-direction: column;
                flex-wrap: nowrap;
              }
              .resource.stacked > .yaml,
              .resource.stacked > .tree {
                flex: none;
              }
            |||;

            {
              local c = self,
              data:: error 'Resource requires data',
              content:: yaml { data:: c.data },
              items:: [],
              groups:: [],
              columns:: 1,
              stacked:: false,
              local links =
                if std.length(c.items) > 0 || std.length(c.groups) > 0 then
                  [list { items:: c.items, groups:: c.groups, columns:: c.columns, style:: ' min-width: 8em;' }]
                else [],
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'div',
                  attributes: { class: if c.stacked then 'resource stacked' else 'resource' },
                  children: if c.stacked then [c.content] + links else links + [c.content],
                },
              ],
            },
          failure:
            local style = |||
              @scope (.failure-card) {
                :scope.card {
                  display: inline-flex;
                  flex-direction: column;
                  gap: 0.5em;
                  padding: 0.75em 1em;
                  border-color: var(--error-color);
                  font-family: monospace;
                }
                .failure-title {
                  margin: 0;
                  color: var(--error-color);
                  font-weight: bold;
                }
                .failure-message {
                  margin: 0;
                  white-space: pre-wrap;
                  overflow-wrap: anywhere;
                }
              }
            |||;

            {
              local c = self,
              failure:: error 'Failure requires failure',
              local code = std.get(c.failure, 'code', null),
              local reason = std.get(c.failure, 'reason', null),
              local message = std.get(c.failure, 'message', null),
              local title = std.join(' ', [std.toString(part) for part in [code, reason] if part != null && part != '']),
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'div',
                  attributes: { class: 'card failure-card', role: 'alert' },
                  children: [
                    { element: 'p', attributes: { class: 'failure-title' }, children: [if title == '' then 'Failure' else title] },
                  ] + (
                    if message == null || message == '' then []
                    else [{ element: 'p', attributes: { class: 'failure-message' }, children: [std.toString(message)] }]
                  ),
                },
              ],
            },
          breadcrumbs:
            local isVar(seg) = std.length(seg) > 0 && seg[0] == '$';
            local varName(seg) = std.substr(seg, 1, std.length(seg) - 1);
            local varValue(node, name) =
              if std.objectHasAll(node, '_vars') && std.objectHas(node._vars, name) then node._vars[name] else std.get(node, name, '');

            local style = |||
              @scope (.breadcrumbs) {
                :scope {
                  font-family: monospace;
                  display: flex;
                  flex-wrap: wrap;
                  align-items: center;
                  gap: 0.4em;
                  width: fit-content;
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.5em 0.75em;
                }
                a {
                  color: var(--primary-color);
                  text-decoration: none;
                  border-radius: 0.5em;
                }
                a:hover {
                  text-decoration: underline;
                }
                a:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                .key {
                  opacity: 0.55;
                }
                .sep {
                  opacity: 0.4;
                }
                .current {
                  color: var(--on-background-color);
                }
              }
            |||;

            local crumbInner = {
              local c = self,
              name:: null,
              value:: error 'crumbInner requires value',
              html:
                if c.name == null then [c.value]
                else [{ element: 'span', attributes: { class: 'key' }, children: [c.name + '/'] }, c.value],
            };

            {
              local c = self,
              pathTemplate:: [],
              node:: {},
              local crumbs =
                std.foldl(
                  function(acc, seg)
                    local entry =
                      if isVar(seg) then
                        local v = varName(seg);
                        local val = std.toString(varValue(c.node, v));
                        { url: acc.url + '/' + v + '/' + val, name: v, value: val }
                      else
                        { url: acc.url + '/' + seg, name: null, value: seg };
                    {
                      url: entry.url,
                      crumbs: acc.crumbs + [{ name: entry.name, value: entry.value, queryPath: entry.url }],
                    },
                  c.pathTemplate,
                  { url: '/root', crumbs: [{ name: null, value: 'root', queryPath: '/root' }] }
                ).crumbs,
              html:
                if std.length(c.pathTemplate) == 0 then []
                else [
                  { element: 'style', children: [style] },
                  {
                    element: 'nav',
                    attributes: { class: 'breadcrumbs' },
                    children: std.flattenArrays([
                      (if i > 0 then [{ element: 'span', attributes: { class: 'sep' }, children: ['›'] }] else []) +
                      [
                        if i == std.length(crumbs) - 1
                        then { element: 'span', attributes: { class: 'current' }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] }
                        else { element: 'a', attributes: { href: crumbs[i].queryPath }, children: [crumbInner { name:: crumbs[i].name, value:: crumbs[i].value }] },
                      ]
                      for i in std.range(0, std.length(crumbs) - 1)
                    ]),
                  },
                ],
            },
          action:
            local controlsLib =
              local text(value) = if value == null then null else std.toString(value);

              local option = {
                local c = self,
                value:: error 'option requires a value',
                selected:: false,
                html: {
                  element: 'option',
                  attributes: { value: c.value, selected: c.selected },
                  children: [c.value],
                },
              };

              local numberControl = {
                local c = self,
                name:: error 'numberControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
                },
              };

              local textControl = {
                local c = self,
                name:: error 'textControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'text', name: c.name, value: c.value },
                },
              };

              local selectControl = {
                local c = self,
                name:: error 'selectControl requires a name',
                options:: error 'selectControl requires options',
                value:: null,
                local current = if c.value == null then '' else std.toString(c.value),
                html: {
                  element: 'select',
                  attributes: { name: c.name },
                  children: [
                    option { value:: v, selected:: v == current }
                    for v in [''] + c.options
                  ],
                },
              };

              local multiSelectControl = {
                local c = self,
                name:: error 'multiSelectControl requires a name',
                options:: error 'multiSelectControl requires options',
                value:: null,
                local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
                html: {
                  element: 'select',
                  attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                  children: [
                    option { value:: v, selected:: std.member(current, v) }
                    for v in c.options
                  ],
                },
              };

              local repeatedTextControl = {
                local c = self,
                name:: error 'repeatedTextControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                  for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
                ],
              };

              local hiddenControl = {
                local c = self,
                name:: error 'hiddenControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                  for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
                ],
              };

              local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

              local itemSpec(spec) =
                local items = std.get(spec, 'items', 'string');
                if std.isObject(items) then items else { type: items };

              local scalarTypes = ['number', 'string', 'boolean'];

              local scalarControl = {
                local c = self,
                spec:: error 'scalarControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(c.spec),
                html:
                  if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                  else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                  else (textControl { name:: c.name, value:: c.value }).html,
              };

              local arrayControl = {
                local c = self,
                spec:: error 'arrayControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(itemSpec(c.spec)),
                html:
                  if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else (repeatedTextControl { name:: c.name, value:: c.value }).html,
              };

              {
                scalarTypes: scalarTypes,
                scalarControl: scalarControl,
                arrayControl: arrayControl,
                hiddenControl: hiddenControl,
              };
            local script = |||
              function isDirty(controls) {
                return Array.prototype.some.call(controls, function (control) {
                  if (control.options) {
                    const defaultIndex = Array.prototype.findIndex.call(control.options, function (option) {
                      return option.defaultSelected;
                    });
                    return control.selectedIndex !== Math.max(defaultIndex, 0);
                  }
                  return control.value !== control.defaultValue;
                });
              }

              if (typeof HTMLElement !== 'undefined') {
                class ActionCard extends HTMLElement {
                  connectedCallback() {
                    this.update = this.update.bind(this);
                    this.addEventListener('input', this.update);
                    this.addEventListener('change', this.update);
                    window.addEventListener('pageshow', this.update);
                    this.update();
                  }

                  disconnectedCallback() {
                    window.removeEventListener('pageshow', this.update);
                  }

                  update() {
                    const apply = this.querySelector('form.apply button');
                    if (!apply) return;
                    apply.disabled = isDirty(this.querySelectorAll('form.params input, form.params select'));
                  }
                }

                if (!customElements.get('action-card')) customElements.define('action-card', ActionCard);
              }

              if (typeof module !== 'undefined' && module.exports) {
                module.exports = { isDirty };
              }
            |||;

            local style = |||
              @scope (.action) {
                :scope {
                  font-family: monospace;
                  display: inline-flex;
                  flex-direction: column;
                  align-items: flex-start;
                  gap: 0.75em;
                  padding: 0.5em;
                }
                p {
                  margin: 0;
                }
                form {
                  margin: 0;
                }
                form.params {
                  display: flex;
                  flex-direction: column;
                  gap: 0.5em;
                }
                label {
                  display: flex;
                  align-items: baseline;
                  gap: 0.75em;
                }
                input, select {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.3em 0.6em;
                }
                input:focus, select:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                .issue {
                  color: var(--error-color);
                }
                .issue.hint {
                  color: inherit;
                  opacity: 0.6;
                }
                .planned {
                  opacity: 0.6;
                }
                .buttons {
                  display: flex;
                  gap: 0.5em;
                  align-self: flex-end;
                }
                button {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.4em 1em;
                  cursor: pointer;
                }
                button:hover {
                  color: var(--primary-color);
                  border-color: var(--primary-color);
                }
                button:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                button:disabled {
                  opacity: 0.4;
                  cursor: not-allowed;
                }
                button:disabled:hover {
                  color: var(--on-background-color);
                  border-color: var(--border-color);
                }
              }
            |||;

            local paramsFormId = 'action-params';

            local planned = {
              local c = self,
              at:: error 'planned requires at',
              html: {
                element: 'p',
                attributes: { class: 'planned' },
                children: [
                  'Planned ',
                  { element: 'time', attributes: { datetime: c.at }, children: [std.strReplace(std.substr(c.at, 0, 19), 'T', ' ')] },
                ],
              },
            };

            local issue = {
              local c = self,
              message:: error 'issue requires a message',
              hint:: false,
              html: {
                element: 'p',
                attributes: { class: if c.hint then 'issue hint' else 'issue' },
                children: [c.message],
              },
            };

            local field = {
              local c = self,
              spec:: error 'field requires a spec',
              params:: {},
              initialValues:: {},
              issues:: [],
              local name = c.spec.name,
              local present = std.objectHas(c.params, name),
              local initial = std.objectHas(c.initialValues, name),
              local value = if present then c.params[name] else if initial then c.initialValues[name] else null,
              html:
                if std.member(controlsLib.scalarTypes, c.spec.type) then [{
                  element: 'label',
                  children: [
                    { element: 'span', children: [name] },
                    controlsLib.scalarControl { spec:: c.spec, value:: value },
                  ],
                }] + [
                  issue { message:: i.message, hint:: !present }
                  for i in c.issues
                  if present || !initial
                ]
                else controlsLib.hiddenControl { name:: name, value:: value },
            };

            local paramsForm = {
              local c = self,
              paramSpecs:: [],
              params:: {},
              initialValues:: {},
              issues:: [],
              html: {
                element: 'form',
                attributes: { id: paramsFormId, class: 'params', method: 'get', autocomplete: 'off' },
                children: [
                  field {
                    spec:: spec,
                    params:: c.params,
                    initialValues:: c.initialValues,
                    issues:: [i for i in c.issues if std.get(i, 'param', null) == spec.name],
                  }
                  for spec in c.paramSpecs
                ],
              },
            };

            local planButton = {
              html: {
                element: 'button',
                attributes: { type: 'submit', form: paramsFormId },
                children: ['Plan'],
              },
            };

            local applyForm = {
              local c = self,
              evaluationId:: error 'applyForm requires an evaluationId',
              label:: 'Apply',
              html: {
                element: 'form',
                attributes: { class: 'apply', method: 'post', action: '/exec' },
                children: [
                  { element: 'input', attributes: { type: 'hidden', name: 'evaluationId', value: c.evaluationId } },
                  { element: 'button', attributes: { type: 'submit' }, children: [c.label] },
                ],
              },
            };

            {
              local c = self,
              evaluationId:: error 'Action requires an evaluationId',
              evaluatedAt:: '',
              summary:: '',
              label:: 'Apply',
              paramSpecs:: [],
              params:: {},
              initialValues:: {},
              action:: null,
              local hasParams = std.length(c.paramSpecs) > 0,
              local issues = if c.action != null && std.objectHas(c.action, 'issues') then c.action.issues else [],
              local applicable = c.action != null && !std.objectHas(c.action, 'issues'),
              local paramNames = [spec.name for spec in c.paramSpecs if std.member(controlsLib.scalarTypes, spec.type)],
              local formIssues = [i for i in issues if !std.member(paramNames, std.get(i, 'param', null))],
              html: [
                { element: 'style', children: [style] },
              ] + (if hasParams then [{ element: 'script', children: [{ html: script }] }] else []) + [
                {
                  element: 'action-card',
                  attributes: { class: 'action card' },
                  children:
                    (if c.summary != '' then [{ element: 'p', children: [c.summary] }] else []) +
                    (if c.evaluatedAt != '' then [planned { at:: c.evaluatedAt }] else []) +
                    [
                      issue { message:: if std.objectHas(i, 'param') then '%s: %s' % [i.param, i.message] else i.message }
                      for i in formIssues
                    ] +
                    (if hasParams then [paramsForm { paramSpecs:: c.paramSpecs, params:: c.params, initialValues:: c.initialValues, issues:: issues }] else []) +
                    [{
                      element: 'div',
                      attributes: { class: 'buttons' },
                      children:
                        (if hasParams then [planButton] else []) +
                        (if applicable then [applyForm { evaluationId:: c.evaluationId, label:: c.label }] else []),
                    }],
                },
              ],
            },
          params:
            local controlsLib =
              local text(value) = if value == null then null else std.toString(value);

              local option = {
                local c = self,
                value:: error 'option requires a value',
                selected:: false,
                html: {
                  element: 'option',
                  attributes: { value: c.value, selected: c.selected },
                  children: [c.value],
                },
              };

              local numberControl = {
                local c = self,
                name:: error 'numberControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'number', step: 'any', name: c.name, value: text(c.value) },
                },
              };

              local textControl = {
                local c = self,
                name:: error 'textControl requires a name',
                value:: null,
                html: {
                  element: 'input',
                  attributes: { type: 'text', name: c.name, value: c.value },
                },
              };

              local selectControl = {
                local c = self,
                name:: error 'selectControl requires a name',
                options:: error 'selectControl requires options',
                value:: null,
                local current = if c.value == null then '' else std.toString(c.value),
                html: {
                  element: 'select',
                  attributes: { name: c.name },
                  children: [
                    option { value:: v, selected:: v == current }
                    for v in [''] + c.options
                  ],
                },
              };

              local multiSelectControl = {
                local c = self,
                name:: error 'multiSelectControl requires a name',
                options:: error 'multiSelectControl requires options',
                value:: null,
                local current = [std.toString(v) for v in (if c.value == null then [] else c.value)],
                html: {
                  element: 'select',
                  attributes: { name: c.name, multiple: true, size: std.min(std.length(c.options), 6) },
                  children: [
                    option { value:: v, selected:: std.member(current, v) }
                    for v in c.options
                  ],
                },
              };

              local repeatedTextControl = {
                local c = self,
                name:: error 'repeatedTextControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'text', name: c.name, value: v } }
                  for v in [std.toString(v) for v in (if c.value == null then [] else c.value)] + ['']
                ],
              };

              local hiddenControl = {
                local c = self,
                name:: error 'hiddenControl requires a name',
                value:: null,
                html: [
                  { element: 'input', attributes: { type: 'hidden', name: c.name, value: std.toString(v) } }
                  for v in if c.value == null then [] else if std.isArray(c.value) then c.value else [c.value]
                ],
              };

              local enumOf(spec) = [std.toString(v) for v in std.get(spec, 'enum', [])];

              local itemSpec(spec) =
                local items = std.get(spec, 'items', 'string');
                if std.isObject(items) then items else { type: items };

              local scalarTypes = ['number', 'string', 'boolean'];

              local scalarControl = {
                local c = self,
                spec:: error 'scalarControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(c.spec),
                html:
                  if std.length(enum) > 0 then (selectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else if c.spec.type == 'boolean' then (selectControl { name:: c.name, options:: ['true', 'false'], value:: c.value }).html
                  else if c.spec.type == 'number' then (numberControl { name:: c.name, value:: c.value }).html
                  else (textControl { name:: c.name, value:: c.value }).html,
              };

              local arrayControl = {
                local c = self,
                spec:: error 'arrayControl requires a spec',
                name:: c.spec.name,
                value:: null,
                local enum = enumOf(itemSpec(c.spec)),
                html:
                  if std.length(enum) > 0 then (multiSelectControl { name:: c.name, options:: enum, value:: c.value }).html
                  else (repeatedTextControl { name:: c.name, value:: c.value }).html,
              };

              {
                scalarTypes: scalarTypes,
                scalarControl: scalarControl,
                arrayControl: arrayControl,
                hiddenControl: hiddenControl,
              };

            local style = |||
              @scope (.table-params) {
                :scope.card {
                  padding: 0.25em;
                }
                :scope {
                  font-family: monospace;
                }
                summary {
                  cursor: pointer;
                  color: var(--primary-color);
                  padding: 0.3em 0.4em;
                  user-select: none;
                }
                form {
                  display: flex;
                  flex-direction: column;
                  align-items: flex-start;
                  gap: 0.75em;
                  margin: 0;
                  padding: 0.3em 0.4em 0.6em;
                }
                .group {
                  display: flex;
                  flex-direction: column;
                  gap: 0.3em;
                }
                .group-title {
                  opacity: 0.6;
                }
                .fields {
                  display: flex;
                  flex-wrap: wrap;
                  align-items: flex-end;
                  gap: 0.5em 1em;
                }
                label {
                  display: flex;
                  flex-direction: column;
                  gap: 0.2em;
                }
                .values {
                  display: flex;
                  flex-direction: column;
                  gap: 0.2em;
                }
                input, select {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.3em 0.6em;
                }
                input:focus, select:focus {
                  outline: 2px solid var(--primary-color);
                  outline-offset: 2px;
                }
                .buttons {
                  display: flex;
                  align-items: center;
                  gap: 0.75em;
                }
                button {
                  font-family: inherit;
                  font-size: inherit;
                  color: var(--on-background-color);
                  background-color: var(--container-low-color);
                  border: 1px solid var(--border-color);
                  border-radius: 0.5em;
                  padding: 0.3em 1em;
                  cursor: pointer;
                }
                button:hover, button:focus {
                  color: var(--primary-color);
                  border-color: var(--primary-color);
                }
                a {
                  color: var(--primary-color);
                }
              }
            |||;

            local isSet(value) = value != null && value != '' && value != [];

            local roleOf(spec) = std.get(spec, 'role', null);

            local field = {
              local c = self,
              spec:: error 'field requires a spec',
              value:: null,
              html: {
                element: 'label',
                children: [
                  { element: 'span', children: [c.spec.name] },
                  if c.spec.type == 'array' then {
                    element: 'div',
                    attributes: { class: 'values' },
                    children: [controlsLib.arrayControl { spec:: c.spec, value:: c.value }],
                  }
                  else controlsLib.scalarControl { spec:: c.spec, value:: c.value },
                ],
              },
            };

            local group = {
              local c = self,
              title:: error 'group requires a title',
              specs:: error 'group requires specs',
              params:: {},
              html: {
                element: 'div',
                attributes: { class: 'group' },
                children: [
                  { element: 'span', attributes: { class: 'group-title' }, children: [c.title] },
                  {
                    element: 'div',
                    attributes: { class: 'fields' },
                    children: [field { spec:: spec, value:: std.get(c.params, spec.name, null) } for spec in c.specs],
                  },
                ],
              },
            };

            local clearLink = {
              local c = self,
              href:: error 'clearLink requires an href',
              html: { element: 'a', attributes: { href: c.href }, children: ['Clear'] },
            };

            {
              local c = self,
              paramSpecs:: [],
              params:: {},
              clearHref:: null,
              open:: true,
              local filterSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'filter'],
              local sortSpecs = [spec for spec in c.paramSpecs if roleOf(spec) == 'sort'],
              local keptSpecs = [spec for spec in c.paramSpecs if !std.member(['filter', 'sort', 'pagination'], roleOf(spec))],
              local active = std.length([spec for spec in filterSpecs + sortSpecs if isSet(std.get(c.params, spec.name, null))]),
              local hasFilters = std.length(filterSpecs) > 0,
              local hasSort = std.length(sortSpecs) > 0,
              local title = if hasFilters && hasSort then 'Filter & sort' else if hasFilters then 'Filter' else 'Sort',
              visible:: hasFilters || hasSort,
              html: [
                { element: 'style', children: [style] },
                {
                  element: 'details',
                  attributes: { class: 'card table-params', open: c.open || active > 0 },
                  children: [
                    { element: 'summary', children: [title + (if active > 0 then ' (%d)' % active else '')] },
                    {
                      element: 'form',
                      attributes: { method: 'get' },
                      children:
                        (if hasFilters then [group { title:: 'Filter', specs:: filterSpecs, params:: c.params }] else []) +
                        (if hasSort then [group { title:: 'Sort', specs:: sortSpecs, params:: c.params }] else []) +
                        [controlsLib.hiddenControl { name:: spec.name, value:: std.get(c.params, spec.name, null) } for spec in keptSpecs] +
                        [{
                          element: 'div',
                          attributes: { class: 'buttons' },
                          children:
                            [{ element: 'button', attributes: { type: 'submit' }, children: ['Apply'] }] +
                            (if active > 0 && c.clearHref != null then [clearLink { href:: c.clearHref }] else []),
                        }],
                    },
                  ],
                },
              ],
            },
        };
        local html = {
          manifestHtml(tree): std.native('invoke:html')('manifestHtml', [tree]),
        };

        local isNode(value) =
          std.type(value) == 'object' && std.objectHas(value, '_node') && std.objectHasAll(value, '_queryPath');

        local collectNeighbors(obj, textPrefix='', exclude=[], linkStrings=false, parent=[]) =
          std.flatMap(
            function(k)
              if std.member(exclude, k) || std.substr(k, 0, 1) == '_' then []
              else
                local value = obj[k];
                local textPath = if textPrefix == '' then k else '%s/%s' % [textPrefix, k];
                if isNode(value) then [{ link: value._queryPath, text: textPath, name:: k, parent:: parent }]
                else if std.type(value) == 'object' then collectNeighbors(value, textPath, exclude, linkStrings, parent + [k])
                else if linkStrings && std.type(value) == 'string' then [{ link: value, text: textPath, external: true, name:: k, parent:: parent }]
                else [],
            std.objectFields(obj)
          );

        local linksItems(obj) =
          local links = std.get(obj, 'links', {});
          if std.type(links) != 'object' then []
          else std.flatMap(
            function(k)
              local value = links[k];
              if isNode(value) then [{ link: value._queryPath, text: k }]
              else if std.type(value) == 'string' then [{ link: value, text: k, external: true }]
              else [],
            std.objectFields(links)
          );

        local filterItems(obj, title, items) =
          local hidden = std.get(std.get(std.get(obj, 'list', {}), 'hiddenItems', {}), title, []);
          [item for item in items if !std.member(hidden, item.text)];

        local groupByParent(prefix, items) =
          if std.all([std.length(item.parent) == 0 for item in items]) then [{ title: prefix, items: items }]
          else
            local titleOf(item) = std.join('/', [prefix] + item.parent);
            [
              { title: title, items: [item { text: item.name } for item in items if titleOf(item) == title] }
              for title in std.set([titleOf(item) for item in items])
            ];

        local linksGroups(obj) =
          local links = std.get(obj, 'links', {});
          if std.type(links) != 'object' then []
          else std.flatMap(
            function(k)
              local value = links[k];
              if std.type(value) == 'object' && !isNode(value) then [
                group
                for parent in groupByParent(k, collectNeighbors(value, linkStrings=true))
                for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
              ]
              else [],
            std.objectFields(links)
          );

        local curatedLinks(obj) =
          std.set([
            item.link
            for item in linksItems(obj) + std.flatMap(function(group) group.items, linksGroups(obj))
          ]);

        local neighborKeys(obj) = [
          k
          for k in std.objectFields(obj)
          if !std.member(['data', '_view', 'links'], k) && std.substr(k, 0, 1) != '_' && std.type(obj[k]) == 'object'
        ];

        local nodeGroupsSpec(obj) = std.get(std.get(obj, 'list', {}), 'nodeGroups', {});

        local nodeGroupedKeys(obj) =
          local spec = nodeGroupsSpec(obj);
          std.set(std.flattenArrays([spec[title] for title in std.objectFields(spec)]));

        local neighborItems(obj) =
          local curated = curatedLinks(obj);
          local grouped = nodeGroupedKeys(obj);
          filterItems(obj, '', [
            { link: obj[k]._queryPath, text: k }
            for k in neighborKeys(obj)
            if isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated) && !std.setMember(k, grouped)
          ] + linksItems(obj));

        local nodeGroups(obj) =
          local spec = nodeGroupsSpec(obj);
          local curated = curatedLinks(obj);
          [
            group
            for title in std.objectFields(spec)
            for group in [{
              title: title,
              items: filterItems(obj, title, [
                { link: obj[k]._queryPath, text: k }
                for k in spec[title]
                if std.objectHas(obj, k) && isNode(obj[k]) && !std.setMember(obj[k]._queryPath, curated)
              ]),
            }]
            if std.length(group.items) > 0
          ];

        local childGroups(obj) =
          local curated = curatedLinks(obj);
          [
            group
            for k in neighborKeys(obj)
            if !isNode(obj[k])
            for parent in groupByParent(k, [item for item in collectNeighbors(obj[k]) if !std.setMember(item.link, curated)])
            for group in [{ title: parent.title, items: filterItems(obj, parent.title, parent.items) }]
            if std.length(group.items) > 0
          ];

        local orderGroups(groups, order) =
          local rank = { [order[i]]: i for i in std.range(0, std.length(order) - 1) };
          local keyed = [
            { group: groups[i], key: std.get(rank, groups[i].title, std.length(order) + i) }
            for i in std.range(0, std.length(groups) - 1)
          ];
          [entry.group for entry in std.sort(keyed, function(entry) entry.key)];

        local neighborGroups(obj) =
          local list = std.get(obj, 'list', {});
          local hidden = std.get(list, 'hiddenGroups', []);
          [
            group
            for group in orderGroups(linksGroups(obj) + childGroups(obj) + nodeGroups(obj), std.get(list, 'groupOrder', []))
            if !std.member(hidden, group.title)
          ];

        local safeGet(obj, path) =
          std.foldl(
            function(acc, k)
              if acc != null && std.isObject(acc) && std.objectHasAll(acc, k) then acc[k] else null,
            path,
            obj
          );

        local baseView = {
          local n = self,
          _view:: {
            fragment: error 'view requires a fragment',
            page: c.page {
              fragment:: n._view.fragment,
              breadcrumbs:: c.breadcrumbs { pathTemplate:: std.get($, '_pathTemplate', []), node:: $ },
            },
            html: html.manifestHtml(self.page),
          },
        };

        local listView = baseView {
          _view+:: {
            fragment: c.list {
              items:: neighborItems($),
              groups:: neighborGroups($),
              columns:: std.get(std.get($, 'list', {}), 'columns', 1),
            },
          },
        };

        local yamlView = baseView {
          _view+:: {
            fragment: c.yaml { data:: $.data },
          },
        };

        local columnValue(item, col) =
          if std.objectHasAll(col, 'value') then col.value(item) else safeGet(item, col.path);

        local isAlphanumeric(ch) =
          (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9');

        local labelWords(label) = [
          word
          for word in std.split(std.join('', [if isAlphanumeric(ch) then ch else ' ' for ch in std.stringChars(label)]), ' ')
          if word != ''
        ];

        local lowerCamelCase(label) =
          local parts = labelWords(std.toString(label));
          if std.length(parts) == 0 then ''
          else std.asciiLower(parts[0]) + std.join('', [std.asciiUpper(part[0]) + part[1:] for part in parts[1:]]);

        local columnKey(col) = std.get(col, 'key', lowerCamelCase(col.label));

        local projectItem(item, columns) = {
          [col.key]: value
          for col in columns
          for value in [columnValue(item, col)]
          if value != null
        };

        local tableView = baseView {
          data:: error 'table requires data',
          local table = std.get($, 'table', {}),
          local at = std.get(table, 'at', ['items']),
          local columns = [col { key: columnKey(col) } for col in std.get(table, 'columns', [])],
          local found = safeGet($.data, at),
          local dataItems = if std.isArray(found) then found else [],
          items: [projectItem(item, columns) for item in dataItems],
          local specs = std.get($, '_paramSpecs', []),
          local params = std.get($, '_params', {}),
          local droppedNames = [spec.name for spec in specs if std.member(['filter', 'sort', 'pagination'], std.get(spec, 'role', null))],
          local cleared = $ { _params: { [k]: params[k] for k in std.objectFields(params) if !std.member(droppedNames, k) } },
          _view+:: {
            fragment:
              c.table {
                items:: $.items,
                columns:: columns,
                rowLinks:: linkspecs.rowLinksFor($, std.get($, 'linkSpecs', []), at),
                pagination:: std.get(std.get($, 'links', {}), 'pagination', null),
                params:: c.params {
                  paramSpecs:: specs,
                  params:: params,
                  open:: std.get(std.get(table, 'params', {}), 'open', true),
                  clearHref:: if std.objectHasAll(cleared, '_queryPath') then cleared._queryPath else null,
                },
              },
          },
        };

        local treeView = baseView {
          _view+:: {
            fragment:
              local tree = std.get($, 'tree', {});
              c.resource {
                items:: neighborItems($),
                groups:: neighborGroups($),
                columns:: std.get(std.get($, 'list', {}), 'columns', 1),
                content:: c.tree {
                  nodes:: std.get(tree, 'nodes', []),
                  item:: std.get(tree, 'item', super.item),
                },
              },
          },
        };

        local resourceView = baseView {
          _view+:: {
            fragment: c.resource {
              data:: $.data,
              items:: neighborItems($),
              groups:: neighborGroups($),
              columns:: std.get(std.get($, 'list', {}), 'columns', 1),
              stacked:: std.get(std.get($, 'resource', {}), 'stacked', false),
            },
          },
        };

        local actionView = baseView {
          _view+:: {
            fragment: c.action {
              evaluationId:: std.get($, '_evaluationId', ''),
              evaluatedAt:: std.get($, '_evaluatedAt', ''),
              summary:: std.get($, '_summary', ''),
              paramSpecs:: std.get($, '_paramSpecs', []),
              params:: std.get($, '_params', {}),
              initialValues:: std.get($, '_paramInitialValues', {}),
              action:: std.get($, '_action', null),
            },
          },
        };

        local failureView = failure.withFailure {
          _view+:: {
            fragment: if $._failure != null then c.failure { failure:: $._failure } else super.fragment,
          },
        };

        local withNode = {
          view+: failureView,
          node: self.view + linkspecs.withLinkSpecs,
        };

        {
          default: { view: listView } + withNode,
          list: { view: listView, component: c.list } + withNode,
          table: { view: tableView, component: c.table } + withNode,
          tree: { view: treeView, component: c.tree } + withNode,
          yaml: { view: yamlView, component: c.yaml } + withNode,
          resource: { view: resourceView, component: c.resource } + withNode,
          action: { view: actionView, component: c.action } + withNode,
          failure: { view: failureView, component: c.failure },
          page: { component: c.page },
          breadcrumbs: { component: c.breadcrumbs },
        };
      local html = {
        manifestHtml(tree): std.native('invoke:html')('manifestHtml', [tree]),
      };
      local charts =
        local line =
          local common =
            local round(v, decimals) =
              if v == null || decimals == null then v
              else
                local factor = std.pow(10, decimals);
                std.round(v * factor) / factor;

            local siPrefixes = [
              { factor: 1e12, suffix: 'TB' },
              { factor: 1e9, suffix: 'GB' },
              { factor: 1e6, suffix: 'MB' },
              { factor: 1e3, suffix: 'KB' },
              { factor: 1, suffix: 'B' },
            ];

            local maxAbsValue(series) =
              std.foldl(
                function(acc, s) std.foldl(
                  function(acc2, point) if point[1] == null then acc2 else std.max(acc2, std.abs(point[1])),
                  s.data,
                  acc
                ),
                series,
                0
              );

            local siScale(maxAbs) =
              local matches = [p for p in siPrefixes if maxAbs >= p.factor];
              if std.length(matches) > 0 then matches[0] else siPrefixes[std.length(siPrefixes) - 1];

            local scaleSeries(series, factor, decimals) = [
              s { data: [[point[0], round(if point[1] == null then null else point[1] / factor, decimals)] for point in s.data] }
              for s in series
            ];

            {
              timeAxis: {
                type: 'time',
                axisLabel: {
                  formatter: {
                    year: '{yyyy}',
                    month: '{MMM}',
                    day: '{MMM} {d}',
                    hour: '{HH}:{mm}',
                    minute: '{HH}:{mm}',
                    second: '{HH}:{mm}:{ss}',
                    none: '{yyyy}-{MM}-{dd}',
                  },
                },
              },
              round: round,
              maxAbsValue: maxAbsValue,
              siScale: siScale,
              scaleSeries: scaleSeries,
            };

          {
            local c = self,
            title:: null,
            series:: [],
            unit:: null,
            decimals:: 2,
            timeMin:: null,
            timeMax:: null,
            option::
              local styled = [
                s { type: 'line', showSymbol: true, symbolSize: 16, itemStyle: { opacity: 0 } }
                for s in c.series
              ];
              local scale = if c.unit == 'bytes' then common.siScale(common.maxAbsValue(styled)) else { factor: 1, suffix: null };
              local allSeries = common.scaleSeries(styled, scale.factor, c.decimals);
              {
                title: { text: c.title },
                tooltip: {
                  trigger: 'axis',
                  axisPointer: { type: 'cross', z: 100, lineStyle: { color: '#888', type: 'dashed' } },
                },
                legend: {
                  data: [{ name: s.name, itemStyle: { opacity: 1 } } for s in allSeries],
                  type: 'scroll',
                  bottom: 0,
                  icon: 'roundRect',
                },
                grid: { top: 40, bottom: 40, containLabel: true },
                xAxis: common.timeAxis + std.prune({ min: c.timeMin, max: c.timeMax }),
                yAxis: { type: 'value' } + (
                  if scale.suffix != null then { axisLabel: { formatter: '{value} ' + scale.suffix } } else {}
                ),
                series: allSeries,
              },
          };
        local stateTimeline =
          local common =
            local round(v, decimals) =
              if v == null || decimals == null then v
              else
                local factor = std.pow(10, decimals);
                std.round(v * factor) / factor;

            local siPrefixes = [
              { factor: 1e12, suffix: 'TB' },
              { factor: 1e9, suffix: 'GB' },
              { factor: 1e6, suffix: 'MB' },
              { factor: 1e3, suffix: 'KB' },
              { factor: 1, suffix: 'B' },
            ];

            local maxAbsValue(series) =
              std.foldl(
                function(acc, s) std.foldl(
                  function(acc2, point) if point[1] == null then acc2 else std.max(acc2, std.abs(point[1])),
                  s.data,
                  acc
                ),
                series,
                0
              );

            local siScale(maxAbs) =
              local matches = [p for p in siPrefixes if maxAbs >= p.factor];
              if std.length(matches) > 0 then matches[0] else siPrefixes[std.length(siPrefixes) - 1];

            local scaleSeries(series, factor, decimals) = [
              s { data: [[point[0], round(if point[1] == null then null else point[1] / factor, decimals)] for point in s.data] }
              for s in series
            ];

            {
              timeAxis: {
                type: 'time',
                axisLabel: {
                  formatter: {
                    year: '{yyyy}',
                    month: '{MMM}',
                    day: '{MMM} {d}',
                    hour: '{HH}:{mm}',
                    minute: '{HH}:{mm}',
                    second: '{HH}:{mm}:{ss}',
                    none: '{yyyy}-{MM}-{dd}',
                  },
                },
              },
              round: round,
              maxAbsValue: maxAbsValue,
              siScale: siScale,
              scaleSeries: scaleSeries,
            };

          {
            local c = self,
            title:: null,
            rows:: [],
            segments:: [],
            timeMin:: null,
            timeMax:: null,
            option::
              local rowIndex = { [c.rows[i]]: i for i in std.range(0, std.length(c.rows) - 1) };
              {
                title: { text: c.title },
                tooltip: { trigger: 'item', formatter: '{b}' },
                grid: { top: 40, bottom: 40, containLabel: true },
                xAxis: common.timeAxis + std.prune({ min: c.timeMin, max: c.timeMax }),
                yAxis: { type: 'category', data: c.rows },
                series: [{
                  type: 'custom',
                  renderItem: 'stateTimeline',
                  encode: { x: [1, 2], y: 0 },
                  data: [
                    { value: [rowIndex[s.row], s.start, s.end, std.get(s, 'label', null)] }
                    + (if std.get(s, 'color', null) != null then { itemStyle: { color: s.color } } else {})
                    + (if std.get(s, 'link', null) != null then { link: s.link } else {})
                    + (local nm = if std.get(s, 'tooltip', null) != null then s.tooltip else std.get(s, 'label', null); if nm != null then { name: nm } else {})
                    for s in c.segments
                  ],
                }],
              },
          };

        {
          line: { chart: line },
          stateTimeline: { chart: stateTimeline },
        };

      local chartJs = |||
        function stateTimelineRenderItem(params, api) {
          var row = api.value(0);
          var start = api.coord([api.value(1), row]);
          var end = api.coord([api.value(2), row]);
          var height = api.size([0, 1])[1] * 0.6;
          var x = start[0];
          var y = start[1] - height / 2;
          var width = Math.max(end[0] - start[0], 1);
          var label = api.value(3);
          var children = [{
            type: 'rect',
            shape: { x: x, y: y, width: width, height: height },
            style: api.style(),
          }];
          if (label != null && label !== '' && width > String(label).length * 7 + 6) {
            children.push({
              type: 'text',
              style: {
                text: String(label),
                x: x + width / 2,
                y: start[1],
                textAlign: 'center',
                textVerticalAlign: 'middle',
                fill: '#fff',
                fontSize: 11,
              },
            });
          }
          return { type: 'group', children: children };
        }

        function withTimeRange(link) {
          var target = new URL(link, window.location.href);
          var current = new URL(window.location.href);
          ['from', 'to'].forEach(function (key) {
            var value = current.searchParams.get(key);
            if (value !== null && !target.searchParams.has(key)) target.searchParams.set(key, value);
          });
          return target.pathname + target.search + target.hash;
        }

        var RENDERERS = { stateTimeline: stateTimelineRenderItem };

        class EchartsChart extends HTMLElement {
          connectedCallback() {
            var self = this;
            if (document.readyState === 'complete') self.init();
            else window.addEventListener('load', function () { self.init(); }, { once: true });
          }

          disconnectedCallback() {
            if (this._resize) window.removeEventListener('resize', this._resize);
            if (this._chart) this._chart.dispose();
          }

          init() {
            var configEl = this.querySelector(':scope > script.echarts-config');
            if (!configEl) return;
            var config = JSON.parse(configEl.textContent);
            var option = config.option;
            var links = config.links || {};

            var dark = window.matchMedia('(prefers-color-scheme: dark)').matches;
            var chart = echarts.init(this, dark ? config.theme : null);
            this._chart = chart;

            option.tooltip = Object.assign({}, option.tooltip, { trigger: 'item' });

            option.brush = {
              xAxisIndex: 'all',
              brushStyle: {
                color: 'rgba(255, 255, 255, 0.08)',
                borderWidth: 0,
              },
            };
            option.toolbox = { show: false };

            (option.series || []).forEach(function (s) {
              if (typeof s.renderItem === 'string' && RENDERERS[s.renderItem]) {
                s.renderItem = RENDERERS[s.renderItem];
              }
            });

            chart.setOption(option);
            this._resize = function () { chart.resize(); };
            window.addEventListener('resize', this._resize);

            chart.dispatchAction({
              type: 'takeGlobalCursor',
              key: 'brush',
              brushOption: { brushType: 'lineX', brushMode: 'single' },
            });
            var pendingRange = null;
            chart.on('brushSelected', function (params) {
              var batch = params.batch && params.batch[0];
              var area = batch && batch.areas && batch.areas[0];
              pendingRange = area && area.coordRange;
            });
            chart.getZr().on('mouseup', function () {
              if (!pendingRange) return;
              var range = pendingRange;
              pendingRange = null;
              var from = new Date(Math.min(range[0], range[1])).toISOString();
              var to = new Date(Math.max(range[0], range[1])).toISOString();
              var url = new URL(window.location.href);
              url.searchParams.set('from', from);
              url.searchParams.set('to', to);
              window.location.href = url.toString();
            });

            var shiftKey = false;
            var cmdKey = false;
            var prevSelected = {};
            var suppress = false;

            var currentSelected = {};
            ((option.legend && option.legend.data) || []).forEach(function (entry) {
              currentSelected[typeof entry === 'string' ? entry : entry.name] = true;
            });
            chart.getZr().on('mousedown', function (e) {
              var ev = e.event;
              shiftKey = !!(ev && ev.shiftKey);
              cmdKey = !!(ev && (ev.ctrlKey || ev.metaKey));
              prevSelected = Object.assign({}, currentSelected);
            });
            chart.on('legendselectchanged', function (params) {
              Object.assign(currentSelected, params.selected);
              if (suppress) return;

              function revertToggle() {
                var toRestore = Object.assign({}, prevSelected);
                suppress = true;
                chart.setOption({ legend: { selected: toRestore } });
                currentSelected = Object.assign({}, toRestore);
                suppress = false;
              }

              if (shiftKey) {
                if (links[params.name]) {
                  revertToggle();
                  if (cmdKey) window.open(withTimeRange(links[params.name]), '_blank');
                  else window.location.href = withTimeRange(links[params.name]);
                } else {
                  revertToggle();
                }
                return;
              }

              if (cmdKey) {
                var names = Object.keys(prevSelected);
                var wasOnlyThisSelected = names.every(function (name) {
                  return name === params.name ? prevSelected[name] : !prevSelected[name];
                });
                var toApply = {};
                if (wasOnlyThisSelected) {
                  names.forEach(function (name) { toApply[name] = true; });
                } else {
                  names.forEach(function (name) { toApply[name] = name === params.name; });
                }
                suppress = true;
                chart.setOption({ legend: { selected: toApply } });
                currentSelected = Object.assign({}, toApply);
                suppress = false;
                return;
              }
            });

            chart.on('click', function (params) {
              if (params.componentType !== 'series' || !shiftKey) return;
              var link = (params.data && params.data.link) || links[params.seriesName];
              if (!link) return;
              link = withTimeRange(link);
              if (cmdKey) window.open(link, '_blank');
              else window.location.href = link;
            });
          }
        }

        if (!customElements.get('echarts-chart')) {
          customElements.define('echarts-chart', EchartsChart);
        }
      |||;

      local echartsSrc = 'https://cdn.jsdelivr.net/npm/echarts@5/dist/echarts.min.js';
      local echartsScript = { element: 'script', attributes: { src: echartsSrc } };
      local componentScript = { element: 'script', children: [{ html: chartJs }] };

      local baseView = {
        local n = self,
        _view:: {
          fragment: error 'view requires a fragment',
          page: a.page.component {
            fragment:: [echartsScript, componentScript, n._view.fragment],
            breadcrumbs:: a.breadcrumbs.component { pathTemplate:: std.get(n, '_pathTemplate', []), node:: n },
          },
          html: html.manifestHtml(self.page),
        },
      };

      local linkPaths(links) = {
        [k]: links[k]._queryPath
        for k in std.objectFields(links)
        if std.isObject(links[k]) && std.objectHasAll(links[k], '_queryPath')
      };

      local panelLinkPaths(node) =
        if node.type == 'panel' then node { chart: node.chart { links: linkPaths(node.chart.links) } }
        else node { children: [panelLinkPaths(child) for child in node.children] };

      local chartView = baseView {
        _view+:: {
          fragment:
            c.panel {
              child:: c.chart {
                option:: $.option,
                links:: linkPaths(std.get($, 'links', {})),
                width:: std.get($, 'width', '100%'),
                height:: std.get($, 'height', '400px'),
              },
            },
        },
      };

      local dashboardView = baseView {
        _view+:: {
          fragment:
            c.panel {
              child:: c.dashboard {
                layout:: panelLinkPaths($.tree),
                height:: std.get($, 'height', '600px'),
              },
            },
        },
      };

      {
        default: { view: chartView + a.failure.view },
        chart: { view: chartView + a.failure.view },
        dashboard: { view: dashboardView + a.failure.view },
        row(flex, children):: { type: 'row', flex: flex, children: children },
        column(flex, children):: { type: 'column', flex: flex, children: children },
        panel(flex, chart):: { type: 'panel', flex: flex, chart: chart },
      } + charts;

    function(query, timeRange)
      local collectItems(node) =
        if node.type == 'panel' then node.chart._telemetryItems
        else std.flattenArrays([collectItems(child) for child in node.children]);

      local resolveTree(node, data, index) =
        if node.type == 'panel' then
          local count = std.length(node.chart._telemetryItems);
          local resolved = node.chart { response:: data { results: data.results[index:index + count] } };
          { node: node { chart: { option: resolved.option, links: resolved.links } }, next: index + count }
        else
          local acc = std.foldl(
            function(acc, child)
              local r = resolveTree(child, data, acc.next);
              { children: acc.children + [r.node], next: r.next },
            node.children,
            { children: [], next: index }
          );
          { node: node { children: acc.children }, next: acc.next };

      a.dashboard.view {
        local n = self,
        datasource:: 'default',
        layout:: error 'Dashboard requires layout',
        _paramSpecs: timeRange.paramSpecs,
        response:: query(n.datasource, collectItems(n.layout), n._params.from, n._params.to),
        data: n.response,
        tree:: resolveTree(n.layout, n.response, 0).node,
        _view+:: {
          local base = super.fragment,
          fragment: base { child:: [(timeRange.nav { from:: n._params.from, to:: n._params.to }).html, base.child] },
        },
      };

  local query = queryLib(time, telemetry);
  local browse = browseLib(query);
  local chartLib = nodesChartLib(query, timeRange);
  local logrecordLib = nodesLogrecordLib(telemetry);

  {
    promql: {
      chart: { base: chartLib.base },
      line: { chart: $.promql.chart.base + chartLib.line },
      stateTimeline: { chart: $.promql.chart.base + chartLib.stateTimeline },
      drilldown: { nodeList: nodeListsDrilldownLib(chain) },
      entity: { nodeList: nodeListsEntityLib(chain, $.promql.list.node, $.promql.drilldown.nodeList, $.logs.node) },
      entities: { nodeList: nodeListsEntitiesLib($.promql.entity.nodeList) },
      list: { node: nodesListLib(browse) },
      labels: { node: nodesLabelsLib(browse) },
      values: { node: nodesValuesLib(browse) },
    },
    logs: {
      node: nodesLogsLib(query, timeRange, $.logs.record),
      record: {
        recordPath:: ['telemetry', 'logrecord', '$type', '$datasource', '$id'],
        node:: logrecordLib,
        nodeList: [[self.recordPath, self.node]],
        graphNode: g.node(self.recordPath, self.node),
      },
    },
    telemetry: {
      dashboard: { node: nodesDashboardLib(query, timeRange) },
    },
  };

local workloadStateTimeline = {
  local t = self,
  local labelled(name, expr) = 'label_replace(0 * (%s) + 1, "state", "%s", "", "")' % [expr, name],
  workload:: error 'workloadStateTimeline requires workload',
  workloadTitle:: error 'workloadStateTimeline requires workloadTitle',
  desiredMetric:: error 'workloadStateTimeline requires desiredMetric',
  leafLink:: 'pods',
  availableMetric:: error 'workloadStateTimeline requires availableMetric',
  readyMetric:: error 'workloadStateTimeline requires readyMetric',
  series(metric, extra=''):: 'max by (cluster, namespace, %s) (%s{%s%s})' % [t.workload, metric, t.matchers, extra],
  desired:: t.series(t.desiredMetric),
  conditions:: error 'workloadStateTimeline requires conditions',
  states:: error 'workloadStateTimeline requires states',
  unhealthy:: error 'workloadStateTimeline requires unhealthy',
  expr:: 'max by (%s, state) (%s)' % [t.groupBy, std.join(' or ', [labelled(s, t.conditions[s]) for s in t.states])],
  colorBy:: '{{state}}',
  rowBy:: '{{%s}}' % t.workload,
  labelBy:: '{{state}}',
  tooltip:: '{{%s}} · {{state}} · {{from}} – {{to}}' % t.workload,
  levels:: {
    root: self.context,
    context: {
      expr:: 'count by (%s, state) (%s)' % [self.groupBy, std.join(' or ', [labelled(s, self.conditions[s]) for s in self.unhealthy])],
      rowBy:: '{{%s}}: {{state}}' % self.groupBy,
      labelBy:: '{{value}}',
      tooltip:: '{{%s}} · {{state}}: {{value}} %ss · {{from}} – {{to}}' % [self.groupBy, self.workload],
    },
  },
};

local capacityTimeline = workloadStateTimeline {
  local t = self,
  local available = '(%s or %s)' % [t.series(t.availableMetric), t.series(t.readyMetric)],
  local heldDesired = 'max by (cluster, namespace, %s) (min_over_time(%s{%s}[5m]))' % [t.workload, t.desiredMetric, t.matchers],
  title:: '%s Capacity %s' % [t.workloadTitle, t.titleGroupBy],
  zeroState:: 'ScaledToZero',
  states:: ['Full', 'ScalingUp', 'Degraded', 'Down', t.zeroState],
  unhealthy:: ['Degraded', 'Down'],
  conditions:: {
    Full: '(%s >= %s) and (%s > 0)' % [available, t.desired, t.desired],
    ScalingUp: '(%s >= %s) < %s' % [available, heldDesired, t.desired],
    Degraded: '(%s > 0) < %s' % [available, heldDesired],
    Down: '(%s == 0) and (%s > 0)' % [available, heldDesired],
    [t.zeroState]: '%s == 0' % t.desired,
  },
  colors:: {
    Full: '#5b8a5b',
    ScalingUp: '#5a7a94',
    Degraded: '#b0902f',
    Down: '#a35454',
    [t.zeroState]: '#7a7a7a',
  },
  levels+:: {
    context+: { title:: 'Unhealthy %s Capacity %s' % [self.workloadTitle, self.titleGroupBy] },
  },
};

local deploymentWorkload = {
  workload:: 'deployment',
  workloadTitle:: 'Deployment',
  desiredMetric:: 'kube_deployment_spec_replicas',
  availableMetric:: 'kube_deployment_status_replicas_available',
  readyMetric:: 'kube_deployment_status_replicas_ready',
  podOwners:: 'max by (cluster, namespace, pod) (label_replace(kube_pod_owner{cluster="%(context)s", namespace="%(namespace)s", owner_kind="ReplicaSet"}, "replicaset", "$1", "owner_name", "(.*)") * on (cluster, namespace, replicaset) group_left () max by (cluster, namespace, replicaset) (kube_replicaset_owner{cluster="%(context)s", namespace="%(namespace)s", owner_kind="Deployment", owner_name="%(deployment)s"}))',
};

local statefulsetWorkload = {
  workload:: 'statefulset',
  workloadTitle:: 'StatefulSet',
  desiredMetric:: 'kube_statefulset_replicas',
  availableMetric:: 'kube_statefulset_status_replicas_available',
  readyMetric:: 'kube_statefulset_status_replicas_ready',
  podOwners:: 'max by (cluster, namespace, pod) (kube_pod_owner{cluster="%(context)s", namespace="%(namespace)s", owner_kind="StatefulSet", owner_name="%(statefulset)s"})',
};

local daemonsetWorkload = {
  workload:: 'daemonset',
  workloadTitle:: 'DaemonSet',
  desiredMetric:: 'kube_daemonset_status_desired_number_scheduled',
  availableMetric:: 'kube_daemonset_status_number_available',
  readyMetric:: 'kube_daemonset_status_number_ready',
  zeroState:: 'NoNodes',
  podOwners:: 'max by (cluster, namespace, pod) (kube_pod_owner{cluster="%(context)s", namespace="%(namespace)s", owner_kind="DaemonSet", owner_name="%(daemonset)s"})',
};

local deploymentRolloutTimeline = workloadStateTimeline + deploymentWorkload {
  local t = self,
  local updated = t.series('kube_deployment_status_replicas_updated'),
  local current = t.series('kube_deployment_status_replicas'),
  local paused = '(%s == 1)' % t.series('kube_deployment_spec_paused'),
  local stuck = '(%s == 1)' % t.series('kube_deployment_status_condition', ', condition="Progressing", status="false", reason="ProgressDeadlineExceeded"'),
  title:: 'Deployment Rollout %s' % t.titleGroupBy,
  states:: ['Settled', 'RollingOut', 'Stuck', 'Paused'],
  unhealthy:: ['Stuck'],
  conditions:: {
    Settled: '((%s == %s) and (%s == %s)) unless %s unless %s' % [updated, t.desired, current, t.desired, paused, stuck],
    RollingOut: '((%s < %s) or (%s > %s)) unless %s unless %s' % [updated, t.desired, current, t.desired, paused, stuck],
    Stuck: '%s unless %s' % [stuck, paused],
    Paused: paused,
  },
  colors:: {
    Settled: '#5b8a5b',
    RollingOut: '#5a7a94',
    Stuck: '#a35454',
    Paused: '#7a7a7a',
  },
  levels+:: {
    context+: { title:: 'Stuck Deployment Rollouts %s' % self.titleGroupBy },
  },
};

local statefulsetRolloutTimeline = workloadStateTimeline + statefulsetWorkload {
  local t = self,
  local outdated = 'max by (cluster, namespace, statefulset) (kube_statefulset_status_update_revision{%s} unless on (cluster, namespace, statefulset, revision) kube_statefulset_status_current_revision{%s})' % [t.matchers, t.matchers],
  title:: 'StatefulSet Rollout %s' % t.titleGroupBy,
  hidden:: ['root', 'context'],
  states:: ['Settled', 'Outdated'],
  unhealthy:: [],
  conditions:: {
    Settled: '%s unless on (cluster, namespace, statefulset) %s' % [t.desired, outdated],
    Outdated: outdated,
  },
  colors:: {
    Settled: '#5b8a5b',
    Outdated: '#5a7a94',
  },
};

local daemonsetRolloutTimeline = workloadStateTimeline + daemonsetWorkload {
  local t = self,
  local updated = t.series('kube_daemonset_status_updated_number_scheduled'),
  title:: 'DaemonSet Rollout %s' % t.titleGroupBy,
  hidden:: ['root', 'context'],
  states:: ['Settled', 'Outdated'],
  unhealthy:: [],
  conditions:: {
    Settled: '%s >= %s' % [updated, t.desired],
    Outdated: '%s < %s' % [updated, t.desired],
  },
  colors:: {
    Settled: '#5b8a5b',
    Outdated: '#5a7a94',
  },
};

local podStateTimeline = {
  local t = self,
  local key = 'cluster, namespace, pod',
  local series(metric, extra='') = 'max by (%s) (%s{%s%s})' % [key, metric, t.podMatchers, extra],
  local phase(name) = '(%s == 1)' % series('kube_pod_status_phase', ', phase="%s"' % name),
  local deletedAt = series('kube_pod_deletion_timestamp'),
  local age = '(time() - %s)' % series('kube_pod_created'),
  local notReady = '(%s == 0)' % series('kube_pod_status_ready', ', condition="true"'),
  local unscheduled = '(%s == 1)' % series('kube_pod_status_scheduled', ', condition="false"'),
  local scheduledPending = '(%s unless on (%s) %s)' % [phase('Pending'), key, unscheduled],
  local runningNotReady = '(%s and on (%s) %s)' % [phase('Running'), key, notReady],
  local young = '(%s < 300)' % age,
  local old = '(%s >= 300)' % age,
  local alive(expr) = '((%s) unless on (%s) %s)' % [expr, key, deletedAt],
  local reason = 'topk by (%s) (1, %s or %s or %s)' % [
    key,
    'max by (%s, reason) (kube_pod_status_reason{%s} == 1)' % [key, t.podMatchers],
    'max by (%s, reason) (kube_pod_container_status_waiting_reason{%s} == 1)' % [key, t.podMatchers],
    'max by (%s, reason) (kube_pod_init_container_status_waiting_reason{%s} == 1)' % [key, t.podMatchers],
  ],
  local labelled(name, expr) = 'label_replace(0 * (%s) + 1, "state", "%s", "", "")' % [expr, name],
  local withReason(expr) = '((%s) * on (%s) group_left (reason) %s or ((%s) unless on (%s) %s))' % [expr, key, reason, expr, key, reason],
  local filtered(expr) = if t.podFilter == null then expr else '(%s) and on (%s) %s' % [expr, key, t.podFilter],
  local perPod(states) = 'max by (%s, state, reason) (%s)' % [t.podGroupBy, withReason(filtered(std.join(' or ', [labelled(s, t.conditions[s]) for s in states])))],
  podMatchers:: t.matchers,
  podGroupBy:: t.groupBy,
  podFilter:: null,
  conditions:: {
    StuckTerminating: '(time() - %s) >= 300' % deletedAt,
    Terminating: '(time() - %s) < 300' % deletedAt,
    Succeeded: alive(phase('Succeeded')),
    Failed: alive(phase('Failed')),
    Unknown: alive(phase('Unknown')),
    Unschedulable: alive('(%s and on (%s) %s) and on (%s) %s' % [phase('Pending'), key, unscheduled, key, old]),
    Starting: alive('(%s or %s or (%s and on (%s) %s)) and on (%s) %s' % [scheduledPending, runningNotReady, phase('Pending'), key, unscheduled, key, young]),
    Pending: alive('%s and on (%s) %s' % [scheduledPending, key, old]),
    NotReady: alive('%s and on (%s) %s' % [runningNotReady, key, old]),
    Ready: alive('%s unless on (%s) %s' % [phase('Running'), key, notReady]),
  },
  states:: ['StuckTerminating', 'Terminating', 'Succeeded', 'Failed', 'Unknown', 'Unschedulable', 'Starting', 'Pending', 'NotReady', 'Ready'],
  unhealthy:: ['StuckTerminating', 'Failed', 'Unknown', 'Unschedulable', 'Pending', 'NotReady'],
  title:: 'Pod State %s' % t.titleGroupBy,
  expr:: perPod(t.states),
  colorBy:: '{{state}}',
  rowBy:: '{{pod}}',
  labelBy:: '{{state}}',
  tooltip:: '{{pod}} · {{state}} {{reason}} · {{from}} – {{to}}',
  colors:: {
    Ready: '#5b8a5b',
    Starting: '#5a7a94',
    Succeeded: '#5a7a94',
    Terminating: '#7a7a7a',
    Pending: '#b0902f',
    Unschedulable: '#b0902f',
    NotReady: '#a35454',
    Failed: '#a35454',
    StuckTerminating: '#a35454',
    Unknown: '#7a7a7a',
  },
  levels:: {
    root: self.context,
    context: {
      expr:: 'count by (%s, state) (%s)' % [self.groupBy, std.join(' or ', [labelled(s, self.conditions[s]) for s in self.unhealthy])],
      title:: 'Unhealthy Pods %s' % self.titleGroupBy,
      rowBy:: '{{%s}}: {{state}}' % self.groupBy,
      labelBy:: '{{value}}',
      tooltip:: '{{%s}} · {{state}}: {{value}} pods · {{from}} – {{to}}' % self.groupBy,
    },
    namespace: {
      expr:: perPod([s for s in self.states if s != 'Ready' && s != 'Succeeded']),
      title:: 'Pods Not Ready %s' % self.titleGroupBy,
    },
  },
};

local workloadPodsTimeline = podStateTimeline {
  local t = self,
  title:: '%s Pods' % t.workloadTitle,
  hidden:: ['root', 'context', 'namespace'],
  podMatchers:: 'cluster="%(context)s", namespace="%(namespace)s"',
  podGroupBy:: 'pod',
  podFilter:: t.podOwners,
};

local containerSeries = {
  local t = self,
  key:: 'cluster, namespace, pod, container',
  usage(metric):: 'max by (%s) (%s{%s, %s})' % [t.key, metric, t.matchers, t.usageMatchers],
  usageRate(metric):: 'max by (%s) (rate(%s{%s, %s}[5m]))' % [t.key, metric, t.matchers, t.usageMatchers],
  state(expr):: 'max by (%s) (%s)' % [t.key, expr],
  withBounds(usage, resource):: std.join(' or ', [
    'label_replace(%s, "series", "usage", "", "")' % usage,
    'label_replace(%s, "series", "request", "", "")' % t.state('kube_pod_container_resource_requests{%s, resource="%s"}' % [t.matchers, resource]),
    'label_replace(%s, "series", "limit", "", "")' % t.state('kube_pod_container_resource_limits{%s, resource="%s"}' % [t.matchers, resource]),
  ]),
  worst(expr):: 'max by (%s) (%s)' % [t.groupBy, expr],
  worstTitle:: if t.groupBy == 'container' then '' else 'of Worst Container ',
};

local nodeSeries = {
  local t = self,
  nodes:: 'max by (cluster, node) (kube_node_info{%s})' % t.matchers,
  fromNodeExporter(expr, by=''):: '(max by (cluster, node%s) ((%s) * on (cluster, instance) group_left (node) %s) and on (cluster, node) %s)' % [by, expr, t.nodeExporterInfo, t.nodes],
  activePods:: '(max by (cluster, namespace, pod) (kube_pod_status_phase{phase=~"Pending|Running"}) == 1)',
  allocatable(resource):: 'max by (cluster, node) (kube_node_status_allocatable{%s, resource="%s"})' % [t.matchers, resource],
  requested(resource)::
    local podKey = 'cluster, namespace, pod, node';
    local containers = 'sum by (%s) (max by (%s, container) (kube_pod_container_resource_requests{%s, resource="%s"}))' % [podKey, podKey, t.matchers, resource];
    local init = 'max by (%s) (kube_pod_init_container_resource_requests{%s, resource="%s"})' % [podKey, t.matchers, resource];
    local effective = 'max by (%s) (label_replace(%s, "source", "containers", "", "") or label_replace(%s, "source", "init", "", ""))' % [podKey, containers, init];
    local requests = 'sum by (cluster, node) (%s * on (cluster, namespace, pod) group_left () %s)' % [effective, t.activePods];
    '100 * (%s or 0 * %s) / %s' % [requests, t.allocatable(resource), t.allocatable(resource)],
  worst(expr):: 'max by (%s) (%s)' % [t.groupBy, expr],
  worstTitle:: if t.groupBy == 'node' then '' else 'of Worst Node ',
};

local nodeStateTimeline = {
  local t = self,
  local key = 'cluster, node',
  local condition(name, status) = '(%s == 1)' % 'max by (%s) (kube_node_status_condition{%s, condition="%s", status="%s"})' % [key, t.matchers, name, status],
  local notReady = '(%s == 0)' % 'max by (%s) (kube_node_status_condition{%s, condition="Ready", status="true"})' % [key, t.matchers],
  local young = '((time() - max by (%s) (kube_node_created{%s})) < 300)' % [key, t.matchers],
  local pressure = 'topk by (%s) (1, label_replace(max by (%s, condition) (kube_node_status_condition{%s, condition=~"MemoryPressure|DiskPressure|PIDPressure|NetworkUnavailable", status="true"}) == 1, "reason", "$1", "condition", "(.*)"))' % [key, key, t.matchers],
  local cordoned = '(%s == 1)' % 'max by (%s) (kube_node_spec_unschedulable{%s})' % [key, t.matchers],
  local labelled(name, expr) = 'label_replace(0 * (%s) + 1, "state", "%s", "", "")' % [expr, name],
  conditions:: {
    Joining: '%s and on (%s) %s' % [notReady, key, young],
    Unreachable: '%s unless on (%s) %s' % [condition('Ready', 'unknown'), key, young],
    NotReady: '%s unless on (%s) %s' % [condition('Ready', 'false'), key, young],
    Pressure: '%s unless on (%s) %s' % [pressure, key, notReady],
    Cordoned: '%s unless on (%s) %s unless on (%s) %s' % [cordoned, key, notReady, key, pressure],
    Ready: '%s unless on (%s) %s unless on (%s) %s' % [condition('Ready', 'true'), key, pressure, key, cordoned],
  },
  states:: ['Joining', 'Unreachable', 'NotReady', 'Pressure', 'Cordoned', 'Ready'],
  unhealthy:: ['Unreachable', 'NotReady', 'Pressure'],
  title:: 'Node State %s' % t.titleGroupBy,
  expr:: 'max by (%s, state, reason) (%s)' % [t.groupBy, std.join(' or ', [labelled(s, t.conditions[s]) for s in t.states])],
  colorBy:: '{{state}}',
  rowBy:: '{{node}}',
  labelBy:: '{{state}}',
  tooltip:: '{{node}} · {{state}} {{reason}} · {{from}} – {{to}}',
  colors:: {
    Ready: '#5b8a5b',
    Joining: '#5a7a94',
    Cordoned: '#7a7a7a',
    Pressure: '#b0902f',
    NotReady: '#a35454',
    Unreachable: '#a35454',
  },
  levels:: {
    root: {
      expr:: 'count by (%s, state) (%s)' % [self.groupBy, std.join(' or ', [labelled(s, self.conditions[s]) for s in self.unhealthy])],
      title:: 'Unhealthy Nodes %s' % self.titleGroupBy,
      rowBy:: '{{%s}}: {{state}}' % self.groupBy,
      labelBy:: '{{value}}',
      tooltip:: '{{%s}} · {{state}}: {{value}} nodes · {{from}} – {{to}}' % self.groupBy,
    },
  },
};

local pvcSeries = {
  local t = self,
  stat(metric):: 'max by (cluster, namespace, persistentvolumeclaim) (%s{%s})' % [metric, t.matchers],
  worst(expr):: 'max by (%s) (%s)' % [t.groupBy, expr],
  worstTitle:: if t.groupBy == 'persistentvolumeclaim' then '' else 'of Worst PVC ',
};

local pvcStateTimeline = {
  local t = self,
  local key = 'cluster, namespace, persistentvolumeclaim',
  local phase(name) = '(max by (%s) (kube_persistentvolumeclaim_status_phase{%s, phase="%s"}) == 1)' % [key, t.matchers, name],
  local young = '((time() - max by (%s) (kube_persistentvolumeclaim_created{%s})) < 300)' % [key, t.matchers],
  local waitsForConsumer = 'max by (%s) (kube_persistentvolumeclaim_info{%s} * on (cluster, storageclass) group_left () max by (cluster, storageclass) (kube_storageclass_info{volume_binding_mode="WaitForFirstConsumer"}))' % [key, t.matchers],
  local resizing = '(max by (%s) (kube_persistentvolumeclaim_status_condition{%s, condition=~"Resizing|FileSystemResizePending", status="true"}) == 1)' % [key, t.matchers],
  local unbound = '(%s unless on (%s) %s)' % [phase('Pending'), key, waitsForConsumer],
  local labelled(name, expr) = 'label_replace(0 * (%s) + 1, "state", "%s", "", "")' % [expr, name],
  conditions:: {
    Lost: phase('Lost'),
    WaitingForConsumer: '%s and on (%s) %s' % [phase('Pending'), key, waitsForConsumer],
    Provisioning: '%s and on (%s) %s' % [unbound, key, young],
    Pending: '%s unless on (%s) %s' % [unbound, key, young],
    Resizing: '%s and on (%s) %s' % [phase('Bound'), key, resizing],
    Bound: '%s unless on (%s) %s' % [phase('Bound'), key, resizing],
  },
  states:: ['Lost', 'WaitingForConsumer', 'Provisioning', 'Pending', 'Resizing', 'Bound'],
  unhealthy:: ['Pending', 'Lost'],
  title:: 'PVC State %s' % t.titleGroupBy,
  expr:: 'max by (%s, state) (%s)' % [t.groupBy, std.join(' or ', [labelled(s, t.conditions[s]) for s in t.states])],
  colorBy:: '{{state}}',
  rowBy:: '{{persistentvolumeclaim}}',
  labelBy:: '{{state}}',
  tooltip:: '{{persistentvolumeclaim}} · {{state}} · {{from}} – {{to}}',
  colors:: {
    Bound: '#5b8a5b',
    Provisioning: '#5a7a94',
    WaitingForConsumer: '#5a7a94',
    Resizing: '#5a7a94',
    Pending: '#b0902f',
    Lost: '#a35454',
  },
  levels:: {
    root: self.context,
    context: {
      expr:: 'count by (%s, state) (%s)' % [self.groupBy, std.join(' or ', [labelled(s, self.conditions[s]) for s in self.unhealthy])],
      title:: 'Unhealthy PVCs %s' % self.titleGroupBy,
      rowBy:: '{{%s}}: {{state}}' % self.groupBy,
      labelBy:: '{{value}}',
      tooltip:: '{{%s}} · {{state}}: {{value}} PVCs · {{from}} – {{to}}' % self.groupBy,
    },
  },
};

{
  a:: telemetry,

  context:: {
    base:: ['telemetry', 'kubernetes'],
    vars:: ['context'],
    labels:: ['cluster'],
    entityPath:: ['kubernetes', '$context'],
    listExpr:: 'count by (%(groupBy)s) (kube_pod_info{%(matchers)s})' % self,
    logs:: {
      all: { expr:: '{cluster="%(context)s"}' % self },
      errors: { expr:: '{cluster="%(context)s"} | detected_level=~"error|critical|fatal"' % self },
    },
    drillDowns:: {},
  },

  namespace:: {
    base:: ['telemetry', 'kubernetes'],
    vars:: ['context', 'namespace'],
    labels:: ['cluster', 'namespace'],
    entityPath:: ['kubernetes', '$context', '$namespace'],
    listExpr:: 'count by (%(groupBy)s) (kube_pod_info{%(matchers)s}) or 0 * count by (%(groupBy)s) (kube_namespace_created{%(matchers)s})' % self,
    logs:: {
      all: { expr:: '{cluster="%(context)s", namespace="%(namespace)s"}' % self },
      errors: { expr:: '{cluster="%(context)s", namespace="%(namespace)s"} | detected_level=~"error|critical|fatal"' % self },
    },
    drillDowns:: {},
  },

  pod:: {
    base:: ['telemetry', 'kubernetes'],
    vars:: ['context', 'namespace', 'pod'],
    labels:: ['cluster', 'namespace', 'pod'],
    entityPath:: ['kubernetes', '$context', '$namespace', '$pod'],
    listExpr:: 'kube_pod_info{%(matchers)s}' % self,
    logs:: {
      all: { expr:: '{cluster="%(context)s", namespace="%(namespace)s"} | pod="%(pod)s"' % self },
      errors: { expr:: '{cluster="%(context)s", namespace="%(namespace)s"} | pod="%(pod)s" | detected_level=~"error|critical|fatal"' % self },
    },
    drillDowns:: {
      state: $.a.promql.stateTimeline.chart + podStateTimeline,
    },
  },

  container:: {
    base:: ['telemetry', 'kubernetes'],
    vars:: ['context', 'namespace', 'pod', 'container'],
    labels:: ['cluster', 'namespace', 'pod', 'container'],
    usageMatchers:: 'image!="", container!="POD"',
    listExpr:: 'kube_pod_container_info{%(matchers)s}' % self,
    logs:: {
      all: { expr:: '{cluster="%(context)s", namespace="%(namespace)s", container="%(container)s"} | pod="%(pod)s"' % self },
      errors: { expr:: '{cluster="%(context)s", namespace="%(namespace)s", container="%(container)s"} | pod="%(pod)s" | detected_level=~"error|critical|fatal"' % self },
    },
    drillDowns:: {
      restarts: $.a.promql.line.chart + containerSeries {
        local t = self,
        local restarts = t.state('increase(kube_pod_container_status_restarts_total{%s}[15m])' % t.matchers),
        local reasons = 'max by (%s, reason) (kube_pod_container_status_last_terminated_reason{%s})' % [t.key, t.matchers],
        expr:: 'sum by (%s, reason) ((%s * on (%s) group_left (reason) %s) or (%s unless on (%s) %s)) > 0' % [t.groupBy, restarts, t.key, reasons, restarts, t.key, reasons],
        legend:: '{{%s}}: {{reason}}' % t.groupBy,
        title:: 'Container Restarts %(titleGroupBy)s(15m)' % self,
      },
      cpu: $.a.promql.line.chart + containerSeries {
        local t = self,
        expr:: 'sum by (%s) (%s)' % [t.groupBy, t.usageRate('container_cpu_usage_seconds_total')],
        title:: 'CPU Usage %(titleGroupBy)s(cores)' % self,
        levels:: {
          container: {
            expr:: t.withBounds(t.usageRate('container_cpu_usage_seconds_total'), 'cpu'),
            legend:: '{{series}}',
          },
        },
      },
      memory: $.a.promql.line.chart + containerSeries {
        local t = self,
        expr:: 'sum by (%s) (%s)' % [t.groupBy, t.usage('container_memory_working_set_bytes')],
        title:: 'Memory Usage %(titleGroupBy)s' % self,
        unit:: 'bytes',
        levels:: {
          container: {
            expr:: t.withBounds(t.usage('container_memory_working_set_bytes'), 'memory'),
            legend:: '{{series}}',
          },
        },
      },
      memoryUtilisation: $.a.promql.line.chart + containerSeries {
        local t = self,
        expr:: t.worst('100 * %s / on (%s) %s' % [t.usage('container_memory_working_set_bytes'), t.key, t.state('kube_pod_container_resource_limits{%s, resource="memory"}' % t.matchers)]),
        title:: 'Memory Utilisation of Limit %(worstTitle)s%(titleGroupBy)s(%%)' % self,
      },
      cpuUtilisation: $.a.promql.line.chart + containerSeries {
        local t = self,
        expr:: t.worst('100 * %s / on (%s) %s' % [t.usageRate('container_cpu_usage_seconds_total'), t.key, t.state('kube_pod_container_resource_requests{%s, resource="cpu"}' % t.matchers)]),
        title:: 'CPU Utilisation of Request %(worstTitle)s%(titleGroupBy)s(%%)' % self,
      },
      throttling: $.a.promql.line.chart + containerSeries {
        local t = self,
        expr:: t.worst('100 * %s / on (%s) %s' % [t.usageRate('container_cpu_cfs_throttled_periods_total'), t.key, t.usageRate('container_cpu_cfs_periods_total')]),
        title:: 'CPU Throttling %(worstTitle)s%(titleGroupBy)s(%% of periods)' % self,
      },
    },
  },

  pvc:: {
    base:: ['telemetry', 'kubernetes'],
    vars:: ['context', 'namespace', 'pvc'],
    entityPath:: ['kubernetes', '$context', '$namespace', '$persistentvolumeclaim'],
    labels:: ['cluster', 'namespace', 'persistentvolumeclaim'],
    titles:: ['Context', 'Namespace', 'PVC'],
    listExpr:: 'kube_persistentvolumeclaim_info{%(matchers)s}' % self,
    drillDowns:: {
      state: $.a.promql.stateTimeline.chart + pvcStateTimeline,
      usage: $.a.promql.line.chart + pvcSeries {
        local t = self,
        expr:: t.worst('100 * %s / %s' % [t.stat('kubelet_volume_stats_used_bytes'), t.stat('kubelet_volume_stats_capacity_bytes')]),
        title:: 'PVC Usage %(worstTitle)s%(titleGroupBy)s(%% of capacity)' % self,
        levels:: {
          pvc: {
            expr:: std.join(' or ', [
              'label_replace(%s, "series", "used", "", "")' % t.stat('kubelet_volume_stats_used_bytes'),
              'label_replace(%s, "series", "capacity", "", "")' % t.stat('kubelet_volume_stats_capacity_bytes'),
              'label_replace(%s, "series", "requested", "", "")' % t.stat('kube_persistentvolumeclaim_resource_requests_storage_bytes'),
            ]),
            legend:: '{{series}}',
            title:: 'PVC Usage',
            unit:: 'bytes',
          },
        },
      },
      inodes: $.a.promql.line.chart + pvcSeries {
        local t = self,
        expr:: t.worst('100 * %s / (%s > 0)' % [t.stat('kubelet_volume_stats_inodes_used'), t.stat('kubelet_volume_stats_inodes')]),
        title:: 'PVC Inodes %(worstTitle)s%(titleGroupBy)s(%% used)' % self,
      },
    },
  },

  deployment:: {
    base:: ['telemetry', 'kubernetes'],
    vars:: ['context', 'namespace', 'deployment'],
    entityPath:: ['kubernetes', '$context', '$namespace', 'apps', '$deployment'],
    labels:: ['cluster', 'namespace', 'deployment'],
    listExpr:: 'kube_deployment_spec_replicas{%(matchers)s}' % self,
    drillDowns:: {
      capacity: $.a.promql.stateTimeline.chart + capacityTimeline + deploymentWorkload,
      rollout: $.a.promql.stateTimeline.chart + deploymentRolloutTimeline,
      pods: $.a.promql.stateTimeline.chart + workloadPodsTimeline + deploymentWorkload,
    },
  },

  statefulset:: {
    base:: ['telemetry', 'kubernetes'],
    vars:: ['context', 'namespace', 'statefulset'],
    entityPath:: ['kubernetes', '$context', '$namespace', 'apps', '$statefulset'],
    labels:: ['cluster', 'namespace', 'statefulset'],
    titles:: ['Context', 'Namespace', 'StatefulSet'],
    listExpr:: 'kube_statefulset_replicas{%(matchers)s}' % self,
    drillDowns:: {
      capacity: $.a.promql.stateTimeline.chart + capacityTimeline + statefulsetWorkload,
      rollout: $.a.promql.stateTimeline.chart + statefulsetRolloutTimeline,
      pods: $.a.promql.stateTimeline.chart + workloadPodsTimeline + statefulsetWorkload,
    },
  },

  daemonset:: {
    base:: ['telemetry', 'kubernetes'],
    vars:: ['context', 'namespace', 'daemonset'],
    entityPath:: ['kubernetes', '$context', '$namespace', 'apps', '$daemonset'],
    labels:: ['cluster', 'namespace', 'daemonset'],
    titles:: ['Context', 'Namespace', 'DaemonSet'],
    listExpr:: 'kube_daemonset_status_desired_number_scheduled{%(matchers)s}' % self,
    drillDowns:: {
      capacity: $.a.promql.stateTimeline.chart + capacityTimeline + daemonsetWorkload,
      rollout: $.a.promql.stateTimeline.chart + daemonsetRolloutTimeline,
      pods: $.a.promql.stateTimeline.chart + workloadPodsTimeline + daemonsetWorkload,
      misscheduled: $.a.promql.line.chart {
        expr:: 'sum by (%(groupBy)s) (max by (cluster, namespace, daemonset) (kube_daemonset_status_number_misscheduled{%(matchers)s})) > 0' % self,
        title:: 'Misscheduled DaemonSet Pods %(titleGroupBy)s' % self,
      },
    },
  },

  node:: {
    base:: ['telemetry', 'kubernetes'],
    vars:: ['context', 'node'],
    labels:: ['cluster', 'node'],
    entityPath:: ['kubernetes', '$context', '$node'],
    nodeExporterInfo:: 'label_replace(max by (cluster, instance, nodename) (node_uname_info), "node", "$1", "nodename", "(.*)")',
    listExpr:: 'count by (%(groupBy)s) (kube_node_info{%(matchers)s})' % self,
    drillDowns:: {
      state: $.a.promql.stateTimeline.chart + nodeStateTimeline,
      cpuRequested: $.a.promql.line.chart + nodeSeries {
        local t = self,
        expr:: t.worst(t.requested('cpu')),
        title:: 'CPU Requested %(worstTitle)s%(titleGroupBy)s(%% of allocatable)' % self,
      },
      memoryRequested: $.a.promql.line.chart + nodeSeries {
        local t = self,
        expr:: t.worst(t.requested('memory')),
        title:: 'Memory Requested %(worstTitle)s%(titleGroupBy)s(%% of allocatable)' % self,
      },
      pods: $.a.promql.line.chart + nodeSeries {
        local t = self,
        local active = 'count by (cluster, node) (max by (cluster, namespace, pod, node) (kube_pod_info{%s}) * on (cluster, namespace, pod) group_left () %s)' % [t.matchers, t.activePods],
        expr:: t.worst('100 * (%s or 0 * %s) / %s' % [active, t.allocatable('pods'), t.allocatable('pods')]),
        title:: 'Pods %(worstTitle)s%(titleGroupBy)s(%% of capacity)' % self,
      },
      cpuUtilisation: $.a.promql.line.chart + nodeSeries {
        local t = self,
        expr:: t.worst(t.fromNodeExporter('100 * (1 - avg by (cluster, instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])))')),
        title:: 'CPU Utilisation %(worstTitle)s%(titleGroupBy)s(%%)' % self,
      },
      memoryUtilisation: $.a.promql.line.chart + nodeSeries {
        local t = self,
        expr:: t.worst(t.fromNodeExporter('100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)')),
        title:: 'Memory Utilisation %(worstTitle)s%(titleGroupBy)s(%%)' % self,
      },
      filesystemUtilisation: $.a.promql.line.chart + nodeSeries {
        local t = self,
        local filesystems = 'fstype!~"tmpfs|ramfs|overlay|squashfs|nsfs|fuse.*|nfs.*|cifs|smb.*|ceph.*|glusterfs|9p", mountpoint!~".*/kubelet/pods/.*"',
        local used = '100 * (1 - node_filesystem_avail_bytes{%s} / node_filesystem_size_bytes{%s}) unless node_filesystem_readonly == 1' % [filesystems, filesystems],
        expr:: t.worst(t.fromNodeExporter(used)),
        title:: 'Filesystem Utilisation %(worstTitle)s%(titleGroupBy)s(%% of worst filesystem)' % self,
        levels:: {
          node: {
            expr:: 'max by (mountpoint) (%s)' % t.fromNodeExporter(used, ', mountpoint'),
            legend:: '{{mountpoint}}',
            title:: 'Filesystem Utilisation (%)',
          },
        },
      },
    },
  },

  nodeList: $.a.promql.entities.nodeList([$.context, $.namespace, $.pod, $.container, $.pvc, $.deployment, $.statefulset, $.daemonset, $.node]),
}
