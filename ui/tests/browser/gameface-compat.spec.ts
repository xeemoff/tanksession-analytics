import { expect, test } from '@playwright/test';
import type { Locator, Page } from '@playwright/test';
import type { Preferences, Snapshot } from '../../src/contracts';
import { mkdir, readFile } from 'node:fs/promises';

// Exercise the game's transport/layout path with synthetic preview data.
// Chromium is not the embedded renderer; the release still needs a client smoke.
async function nativeHost(page: Page, appearance: Partial<Pick<Preferences, 'theme' | 'contrast' | 'density' | 'motion'>> = {}) {
  await page.addInitScript(visual => {
    const listeners = new Map<string, (...args: unknown[]) => void>();
    window.isDomBuilt = true;
    window.engine = {
      whenReady: Promise.resolve(),
      on: (name, callback) => { listeners.set(name, callback); },
      off: name => { listeners.delete(name); }
    };
    window.viewEnv = { addDataChangedCallback: () => 0, removeDataChangedCallback: () => {}, resizeViewPx: () => {} };
    window.model = {
      payload: '', onClose: () => {},
      onRequest: async ({ payload }: { payload: string }) => {
        const values = JSON.parse(payload);
        const query = new URLSearchParams();
        for (const key of ['request_id', 'window', 'vehicle', 'page', 'history_query', 'history_sort']) {
          if (values[key] !== undefined) query.set(key, String(values[key]));
        }
        const response = await fetch('/api/snapshot?' + query);
        const snapshot = await response.json();
        if (snapshot.workspace) Object.assign(snapshot.workspace.preferences, visual);
        window.model!.payload = JSON.stringify({ ...snapshot, source: 'game' });
        listeners.get('viewEnv.onDataChanged')?.();
      }
    };
  }, appearance);
  await page.setViewportSize({ width: 1120, height: 800 });
  await page.goto('/');
  await expect(page.getByTestId('battle-count')).toBeVisible();
}

test('native transport keeps the history pager below all rows and card counters on one line', async ({ page }) => {
  await nativeHost(page);
  await page.getByRole('button', { name: 'История боёв', exact: true }).click();
  const row = page.getByRole('table', { name: 'Последние бои' }).getByRole('row').last();
  const pager = page.locator('.history-pages');
  const rowBox = await row.boundingBox();
  const pagerBox = await pager.boundingBox();
  expect(rowBox).not.toBeNull();
  expect(pagerBox).not.toBeNull();
  expect(pagerBox!.y).toBeGreaterThanOrEqual(rowBox!.y + rowBox!.height + 8);
  await expect(page.getByRole('button', { name: 'Первая страница боёв' })).toHaveClass(/is-disabled/);
  await expect(page.getByRole('button', { name: 'Следующая страница боёв' })).toHaveClass(/is-enabled/);
  const open = page.getByRole('button', { name: 'Подробности боя 1', exact: true });
  expect(await open.evaluate(button => getComputedStyle(button).color)).not.toBe('rgb(0, 0, 0)');
  expect(await open.evaluate(button => parseFloat(getComputedStyle(button).fontSize))).toBeGreaterThanOrEqual(14);
  await mkdir('test-results', { recursive: true });
  await page.screenshot({ path: 'test-results/hangar-native-compat-history.png', animations: 'disabled' });

  await page.getByRole('button', { name: 'Аналитика', exact: true }).click();
  await page.getByRole('button', { name: 'Техника', exact: true }).click();
  const counter = page.locator('.vehicle-collection .page-controls > span');
  expect(await counter.evaluate(element => element.childNodes.length)).toBe(1);
  await expect(counter).toHaveText(/^1 \/ \d+$/);
  expect(await counter.evaluate(element => getComputedStyle(element).whiteSpace)).toBe('nowrap');
  await page.screenshot({ path: 'test-results/hangar-native-compat-vehicles.png', animations: 'disabled' });
});

test('native search applies Find and Enter once each without an HTML form submit event', async ({ page }) => {
  await nativeHost(page);
  await page.getByRole('button', { name: 'История боёв', exact: true }).click();
  await page.getByRole('button', { name: 'Следующая страница боёв' }).click();
  await expect(page.getByTestId('history-page')).toHaveText(/^2 \/ /);
  await page.evaluate(() => document.addEventListener('submit', event => {
    event.preventDefault();
    event.stopImmediatePropagation();
  }, true));
  const searches: string[] = [];
  page.on('request', request => {
    const url = new URL(request.url());
    if (url.pathname === '/api/snapshot') searches.push(url.searchParams.get('history_query') || '');
  });
  const search = page.getByRole('searchbox', { name: 'Поиск по всей истории' });
  await search.fill('  zzzz999  ');
  await page.getByRole('button', { name: 'Найти', exact: true }).click();
  await expect(page.locator('.history-no-results')).toContainText('Совпадений не найдено');
  await expect(page.getByTestId('history-page')).toHaveText('1 / 1');
  await search.fill('');
  await search.press('Enter');
  await expect(page.locator('.history-scroll .history-row')).toHaveCount(5);
  expect(searches).toEqual(['zzzz999', '']);
});

async function contrastRatio(element: Locator, property: 'color' | 'backgroundColor' | 'borderTopColor' = 'color'): Promise<number> {
  return element.evaluate((node, foregroundProperty) => {
    function luminance(color: string) {
      const [r, g, b] = color.match(/[\d.]+/g)!.slice(0, 3).map(channel => {
        const value = Number(channel) / 255;
        return value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4);
      });
      return r * 0.2126 + g * 0.7152 + b * 0.0722;
    }
    const foreground = luminance(getComputedStyle(node)[foregroundProperty]);
    let surface: Element | null = foregroundProperty === 'color' ? node : node.parentElement;
    while (surface && getComputedStyle(surface).backgroundColor === 'rgba(0, 0, 0, 0)') surface = surface.parentElement;
    if (!surface) throw new Error('No painted background for this text');
    const background = luminance(getComputedStyle(surface).backgroundColor);
    return (Math.max(foreground, background) + 0.05) / (Math.min(foreground, background) + 0.05);
  }, property);
}

test('light theme keeps selected picker text, pagination and empty search results legible', async ({ page }) => {
  await nativeHost(page, { theme: 'light', contrast: 'high' });
  await expect(page.locator('.panel')).toHaveClass(/theme-light/);
  const picker = page.getByRole('button', { name: 'Выбрать танк' });
  await picker.click();
  const selected = page.getByRole('option', { selected: true });
  expect(await contrastRatio(selected)).toBeGreaterThanOrEqual(4.5);
  await selected.hover();
  expect(await contrastRatio(selected)).toBeGreaterThanOrEqual(4.5);
  await picker.click();
  await page.getByRole('button', { name: 'История боёв', exact: true }).click();
  expect(await contrastRatio(page.getByTestId('history-page'))).toBeGreaterThanOrEqual(4.5);
  await page.getByRole('searchbox', { name: 'Поиск по всей истории' }).fill('zzzz999');
  await page.getByRole('button', { name: 'Найти', exact: true }).click();
  await expect(page.locator('.history-no-results')).toBeVisible();
  for (const selector of ['strong', 'span']) {
    expect(await contrastRatio(page.locator('.history-no-results > ' + selector))).toBeGreaterThanOrEqual(4.5);
  }
});

test('light rolling chart accepts clicks at both ends and skips missing results when stepping', async ({ page }) => {
  const series = [980, null, 910, 1020, 950, 1050, 1080, 1120].map((avg_damage, index) => ({
    battle: 10 + index, avg_damage, known_damage: avg_damage === null ? 6 : 7
  }));
  await page.route('**/api/snapshot?*', async route => {
    const data: Snapshot = await (await route.fetch()).json();
    await route.fulfill({ json: { ...data, series } });
  });
  await nativeHost(page, { theme: 'light' });
  const button = (name: string) => page.getByRole('button', { name, exact: true });
  await button('Динамика и цели').click();
  const bars = page.getByRole('group', { name: 'Урон отдельных боёв' }).getByRole('button');
  const detail = page.getByTestId('damage-detail');
  const previous = await detail.innerText();
  await bars.first().click();
  await expect(detail).not.toHaveText(previous);
  await expect(bars.first()).toHaveAttribute('aria-pressed', 'true');
  await button('Скользящее среднее').click();
  const points = page.getByRole('group', { name: 'Динамика среднего урона' }).locator('button.trend-point[data-trend-index]');
  const known = series.filter(point => point.avg_damage !== null);
  await expect(points).toHaveCount(known.length);
  for (const point of await points.all()) {
    const box = (await point.boundingBox())!;
    expect(box.width).toBeGreaterThanOrEqual(28);
    expect(box.height).toBeGreaterThanOrEqual(32);
  }
  for (const selector of ['.chart-axis span', '.chart-range span']) {
    const sizes = await page.locator(selector).evaluateAll(nodes => nodes.map(node => parseFloat(getComputedStyle(node).fontSize)));
    expect(sizes.length).toBeGreaterThan(0);
    expect(Math.min(...sizes)).toBeGreaterThanOrEqual(13);
  }
  const selected = async (index: number) => {
    await expect(points.nth(index)).toHaveAttribute('aria-pressed', 'true');
    await expect(page.getByTestId('trend-detail')).toContainText('Бой ' + known[index].battle);
  };
  // Click the painted markers themselves as well as the larger HTML targets.
  const dots = page.locator('.trend-svg circle');
  await expect(dots).toHaveCount(known.length);
  for (let i = 0; i < known.length; i++) {
    const dot = (await dots.nth(i).boundingBox())!;
    await page.mouse.click(dot.x + dot.width / 2, dot.y + dot.height / 2);
    await selected(i);
  }
  await points.first().click();
  await selected(0);
  await points.first().press('ArrowRight');
  await selected(1);
  await points.nth(1).press('ArrowLeft');
  await selected(0);
  await points.last().click();
  await selected(known.length - 1);
  await button('Предыдущая точка').click();
  await selected(known.length - 2);
  await button('Следующая точка').click();
  await selected(known.length - 1);
});

test('goal shows the exact excess with a filled high-contrast bar on both charts', async ({ page }) => {
  await page.route('**/api/snapshot?*', async route => {
    const data: Snapshot = await (await route.fetch()).json();
    data.goals = [{ vehicle: 'IS-7', target: 1000, window: 10, battles: 10, known_damage: 10,
      avg_damage: 1225.5, damage_total: 12255, status: 'achieved' }];
    await route.fulfill({ json: data });
  });
  await nativeHost(page, { theme: 'light' });
  await page.getByRole('button', { name: 'Динамика и цели' }).click();
  const track = page.getByRole('progressbar', { name: 'Прогресс среднего урона' });
  await expect(track).toHaveAttribute('aria-valuenow', '100');
  await expect(track).toHaveCSS('height', '12px');
  expect(await contrastRatio(track.locator('.progress-fill'), 'backgroundColor')).toBeGreaterThanOrEqual(3);
  await expect(page.locator('.goal-values strong')).toHaveText('1 225,5');
  await expect(page.getByTestId('goal-excess')).toContainText('+22,55%');
  await page.getByRole('button', { name: 'Скользящее среднее', exact: true }).click();
  await expect(page.getByTestId('goal-excess')).toContainText('+22,55%');
  await expect(page.getByTestId('goal-excess')).toBeInViewport();
});

test('goal coverage reads as one continuous text node in the embedded layout', async ({ page }) => {
  await nativeHost(page);
  await page.getByRole('button', { name: 'Динамика и цели', exact: true }).click();
  const note = page.locator('.goal-card .tiny');
  await expect(note).toHaveText(/Урон известен в \d+ боях\./);
  expect(await note.evaluate(element => element.childNodes.length)).toBe(1);
  await expect(note).toHaveCSS('white-space', 'normal');
});

for (const legacyGeometry of [false, true]) test('native wheel, text buttons and keys work ' + (legacyGeometry ? 'without clientHeight (pre-1.54)' : 'with modern geometry'), async ({ page }) => {
  await nativeHost(page);
  await page.getByRole('button', { name: 'Отчёты', exact: true }).click();
  const area = page.locator('#panel-content');
  if (legacyGeometry) {
    await area.evaluate(element => Object.defineProperty(element, 'clientHeight', { configurable: true, get: () => undefined }));
    expect(await area.evaluate(element => element.clientHeight)).toBeUndefined();
  }
  const end = await area.evaluate(element => element.scrollHeight - (element as HTMLElement).offsetHeight);
  expect(end).toBeGreaterThan(96);
  const box = (await area.boundingBox())!;
  await page.mouse.move(box.x + box.width - 16, box.y + box.height / 2);
  await page.mouse.wheel(0, -120);
  await expect.poll(() => area.evaluate(element => element.scrollTop)).toBe(96);
  await page.mouse.wheel(0, 120);
  await expect.poll(() => area.evaluate(element => element.scrollTop)).toBe(0);
  const down = page.getByRole('button', { name: 'Прокрутить вниз', exact: true });
  await expect(down).toHaveText('Вниз');
  await expect(page.getByRole('button', { name: 'Прокрутить вверх', exact: true })).toHaveText('Вверх');
  await expect(down).toBeInViewport();
  await down.click();
  await expect.poll(() => area.evaluate(element => element.scrollTop)).toBe(Math.min(192, end));
  await page.getByRole('button', { name: 'Прокрутить вверх', exact: true }).click();
  await expect.poll(() => area.evaluate(element => element.scrollTop)).toBe(0);
  await area.focus();
  await page.keyboard.press('End');
  await expect.poll(() => area.evaluate(element => element.scrollTop >= element.scrollHeight - (element as HTMLElement).offsetHeight - 1)).toBe(true);
  const bottom = await area.evaluate(element => element.scrollTop);
  await page.mouse.move(box.x + box.width - 16, box.y + box.height / 2);
  await page.mouse.wheel(0, -120);
  await page.mouse.wheel(0, -120);
  await expect.poll(() => area.evaluate(element => element.scrollTop)).toBe(bottom);
  await expect(down).toBeInViewport();
  await expect(page.locator('.report-economy')).toBeInViewport({ ratio: 1 });
  if (legacyGeometry) await page.screenshot({ path: 'test-results/hangar-native-compat-report-bottom.png', animations: 'disabled' });
  await page.keyboard.press('Home');
  await expect.poll(() => area.evaluate(element => element.scrollTop)).toBe(0);
  await page.mouse.wheel(0, 120);
  await page.mouse.wheel(0, 120);
  await expect.poll(() => area.evaluate(element => element.scrollTop)).toBe(0);
});

test('native report period controls stay in a horizontal row and inside the panel', async ({ page }) => {
  await nativeHost(page);
  await page.getByRole('button', { name: 'Отчёты', exact: true }).click();
  const periods = page.getByRole('group', { name: 'Период отчёта' });
  for (const width of [1120, 900]) {
    await page.setViewportSize({ width, height: 800 });
    await expect(periods).toHaveCSS('flex-direction', 'row');
    const buttons = await periods.getByRole('button').all();
    const boxes = await Promise.all(buttons.map(button => button.boundingBox()));
    expect(boxes).toHaveLength(3);
    for (const box of boxes) {
      expect(box).not.toBeNull();
      expect(Math.abs(box!.y - boxes[0]!.y)).toBeLessThan(1);
      expect(box!.x + box!.width).toBeLessThanOrEqual(width);
    }
    if (width === 1120) await page.screenshot({ path: 'test-results/hangar-native-compat-report-periods.png', animations: 'disabled' });
    await buttons[1].click();
    await expect(buttons[1]).toHaveAttribute('aria-pressed', 'true');
  }
});

test('native analytics dimension and activity choices stay on one row', async ({ page }) => {
  await nativeHost(page);
  await page.getByRole('button', { name: 'Аналитика', exact: true }).click();
  const tabs = page.getByRole('group', { name: 'Разделы аналитики' });
  for (const width of [1120, 900, 640]) {
    await page.setViewportSize({ width, height: 800 });
    for (const [tab, label] of [['Срезы результатов', 'Срез результатов'], ['Активность', 'Группировка активности']]) {
      await tabs.getByRole('button', { name: tab, exact: true }).click();
      const buttons = page.getByRole('group', { name: label }).getByRole('button');
      const boxes = await buttons.evaluateAll(items => items.map(item => item.getBoundingClientRect().toJSON()));
      expect(boxes.length).toBeGreaterThan(1);
      for (const box of boxes) {
        expect(box.top).toBe(boxes[0].top);
        expect(box.right).toBeLessThanOrEqual(width);
      }
      await buttons.last().click();
      await expect(buttons.last()).toHaveAttribute('aria-pressed', 'true');
    }
  }
});

test('browser demo keeps ordinary positive-down wheel scrolling without native controls', async ({ page }) => {
  await page.setViewportSize({ width: 1120, height: 650 });
  await page.goto('/?demo=1');
  await expect(page.getByTestId('battle-count')).toBeVisible();
  await page.getByRole('button', { name: 'Отчёты', exact: true }).click();
  const area = page.locator('#panel-content');
  await expect(page.getByRole('group', { name: 'Прокрутка панели' })).toHaveCount(0);
  const box = (await area.boundingBox())!;
  await page.mouse.move(box.x + box.width - 16, box.y + box.height / 2);
  await page.mouse.wheel(0, 120);
  await expect.poll(() => area.evaluate(element => element.scrollTop)).toBeGreaterThan(0);
});

test('a delayed native read keeps the paint preferences and hides previous data on every history control', async ({ page }) => {
  await nativeHost(page, { theme: 'light', contrast: 'high', density: 'compact', motion: 'reduced' });
  await page.getByRole('button', { name: 'История боёв', exact: true }).click();
  const panel = page.locator('.panel');
  const before = await panel.getAttribute('class');
  const search = page.getByRole('searchbox', { name: 'Поиск по всей истории' });
  const requests: URL[] = [];
  page.on('request', request => {
    const url = new URL(request.url());
    if (url.pathname === '/api/snapshot') requests.push(url);
  });
  async function read(action: () => Promise<void>, parameter?: [string, string]) {
    let release!: () => void;
    const gate = new Promise<void>(resolve => { release = resolve; });
    await page.route('**/api/snapshot?*', async route => { await gate; await route.continue(); }, { times: 1 });
    const previousCount = requests.length;
    try {
      await action();
      await expect(page.locator('.loading-state')).toBeVisible();
      await expect(panel).toHaveAttribute('class', before!);
      await expect(page.locator('main')).toHaveClass(/theme-light/);
      await expect(page.locator('.screen-content')).toHaveCount(0);
      await expect(page.getByRole('table')).toHaveCount(0);
    } finally {
      release();
    }
    await expect(panel).toHaveAttribute('aria-busy', 'false');
    await expect(page.locator('.history-section')).toBeVisible();
    expect(requests).toHaveLength(previousCount + 1);
    if (parameter) expect(requests[previousCount].searchParams.get(parameter[0])).toBe(parameter[1]);
  }
  await search.fill('zzzz999');
  await read(() => page.getByRole('button', { name: 'Найти', exact: true }).click(), ['history_query', 'zzzz999']);
  await expect(page.locator('.history-no-results')).toBeVisible();
  await search.fill('');
  await read(() => search.press('Enter'), ['history_query', '']);
  await read(() => page.getByRole('button', { name: 'Старые', exact: true }).click(), ['history_sort', 'time_asc']);
  await read(() => page.getByRole('button', { name: 'Следующая страница боёв' }).click(), ['page', '1']);
  await read(() => page.getByRole('button', { name: '30 боёв', exact: true }).click(), ['window', '30']);
  await page.getByRole('button', { name: 'Выбрать танк' }).click();
  await read(() => page.getByRole('option').nth(1).click());
  await read(() => page.getByRole('button', { name: 'Обновить статистику' }).click());
});

test('loss of account resets appearance, the vehicle filter and the previously open section', async ({ page }) => {
  await nativeHost(page, { theme: 'light', contrast: 'high' });
  await page.getByRole('button', { name: 'Разобрать последнюю машину' }).click();
  const picker = page.getByRole('button', { name: 'Выбрать танк' });
  await expect(picker).not.toContainText('Вся техника');
  await page.getByRole('button', { name: 'Настройки', exact: true }).click();
  await expect(page.getByRole('region', { name: 'Настройки TankSession' })).toBeVisible();
  const unavailable = JSON.parse(await readFile('../sample_data/ui/account_unavailable.json', 'utf8'));
  await page.route('**/api/snapshot?*', route => {
    const params = new URL(route.request().url()).searchParams;
    return route.fulfill({ json: { ...unavailable, request_id: params.get('request_id'),
      selection: { ...unavailable.selection, vehicle: params.get('vehicle') } } });
  }, { times: 1 });
  await page.getByRole('button', { name: 'Обновить статистику' }).click();
  await expect(page.getByRole('heading', { name: 'Аккаунт ещё не определён' })).toBeVisible();
  await expect(page.locator('.panel')).toHaveClass('panel theme-hangar');
  await expect(picker).toContainText('Вся техника');
  await expect(page.getByRole('region', { name: 'Настройки TankSession' })).toHaveCount(0);
  await expect(page.getByTestId('battle-count')).toHaveCount(0);
});

const resultNames = { win: 'Победа', draw: 'Ничья', loss: 'Поражение', unknown: 'Неизвестно' } as const;
const outcomes = ['win', 'draw', 'loss', 'unknown'] as const;
for (const theme of ['hangar', 'slate', 'light'] as const) {
  for (const contrast of ['standard', 'high'] as const) {
    test('history, details and damage bars share readable outcome labels in ' + theme + '/' + contrast, async ({ page }) => {
      await page.route('**/api/snapshot?*', async route => {
        const response = await route.fetch();
        const data: Snapshot = await response.json();
        for (const [index, outcome] of outcomes.entries()) {
          data.history[index].outcome = outcome === 'unknown' ? null : outcome;
          data.insights!.recent_damage[index] = { ...data.insights!.recent_damage[index], outcome, damage: 1000 };
        }
        await route.fulfill({ response, json: data });
      });
      await nativeHost(page, { theme, contrast });
      await page.getByRole('button', { name: 'История боёв', exact: true }).click();
      const rows = page.locator('.history-scroll .history-row');
      const markerColors = new Map<string, string>();
      for (const [index, outcome] of outcomes.entries()) {
        const label = rows.nth(index).locator('.result-' + outcome);
        await expect(label).toHaveText(resultNames[outcome]);
        const color = await label.evaluate(node => getComputedStyle(node).color);
        expect(await contrastRatio(label)).toBeGreaterThanOrEqual(4.5);
        const marker = label.locator('.result-dot');
        markerColors.set(outcome, await marker.evaluate(node => getComputedStyle(node).backgroundColor));
        await rows.nth(index).getByRole('button').click();
        const detail = page.locator('.battle-detail .result-' + outcome);
        await expect(detail).toHaveText(resultNames[outcome]);
        await expect(detail).toHaveCSS('color', color);
        expect(await contrastRatio(detail)).toBeGreaterThanOrEqual(4.5);
        await page.getByRole('button', { name: 'К списку боёв' }).click();
      }
      expect(new Set(markerColors.values()).size).toBe(4);
      await page.getByRole('button', { name: 'Динамика и цели', exact: true }).click();
      const bars = page.getByRole('group', { name: 'Урон отдельных боёв' }).getByRole('button');
      for (const [index, outcome] of outcomes.entries()) {
        const bar = bars.nth(index);
        await expect(bar).toHaveAccessibleName(new RegExp(resultNames[outcome]));
        await bar.click();
        const fill = bar.locator('.damage-bar');
        await expect(fill).toHaveCSS('background-color', markerColors.get(outcome)!);
        const bordered = await fill.evaluate(node => parseFloat(getComputedStyle(node).borderTopWidth) >= 1);
        expect(await contrastRatio(fill, bordered ? 'borderTopColor' : 'backgroundColor')).toBeGreaterThanOrEqual(3);
        await expect(page.getByTestId('damage-detail').locator('.outcome-label')).toHaveText(resultNames[outcome]);
      }
    });
  }
}

test('light Coach shows both impact scenarios and their hints in the game-sized panel', async ({ page }) => {
  await nativeHost(page, { theme: 'light', contrast: 'high' });
  await page.getByRole('button', { name: 'Выбрать танк' }).click();
  await page.getByRole('option', { name: /IS-7/ }).click();
  await page.getByRole('button', { name: 'Наблюдения и цель', exact: true }).click();
  const panel = page.getByRole('region', { name: 'Влияние одного боя' });
  await expect(panel).toBeInViewport({ ratio: 0.98 });
  const low = panel.getByRole('button', { name: 'Без минимума' });
  await low.hover();
  await expect(page.getByRole('tooltip')).toContainText('Нулевой урон тоже учитывается');
  await low.click();
  await expect(panel).toContainText('наименьшим уроном');
  await page.mouse.move(0, 0);
  await expect(page.getByRole('tooltip')).toHaveCount(0);
  await expect(page.getByRole('heading', { name: /Наблюдения и цель · IS-7/ })).toBeInViewport();
  await expect(page.getByRole('button', { name: 'К сравнению', exact: true })).toBeInViewport();
  expect(await panel.evaluate(node => node.scrollWidth <= node.clientWidth)).toBe(true);
  await page.screenshot({ path: 'test-results/hangar-coach-impact-light.png', animations: 'disabled' });
});

async function expectCoachButton(button: Locator) {
  await expect(button).toBeInViewport({ ratio: 0.98 });
  const style = await button.evaluate(node => {
    const css = getComputedStyle(node);
    return {
      border: parseFloat(css.borderTopWidth), size: parseFloat(css.fontSize), weight: Number(css.fontWeight),
      height: node.getBoundingClientRect().height, fits: node.scrollWidth <= node.clientWidth,
    };
  });
  expect(style.border).toBeGreaterThanOrEqual(1);
  expect(style.size).toBeGreaterThanOrEqual(14);
  expect(style.weight).toBeGreaterThanOrEqual(600);
  expect(style.height).toBeGreaterThanOrEqual(34);
  expect(style.fits).toBe(true);
  expect(await contrastRatio(button, 'borderTopColor')).toBeGreaterThanOrEqual(3);
  expect(await contrastRatio(button)).toBeGreaterThanOrEqual(4.5);
}

test('light Coach explanation keeps legible text on hover and keyboard focus', async ({ page }) => {
  await nativeHost(page, { theme: 'light' });
  const shortcut = page.getByRole('button', { name: 'Разобрать последнюю машину' });
  await expectCoachButton(shortcut);
  await shortcut.click();
  await page.mouse.move(0, 0);
  const button = page.getByRole('button', { name: 'Как рассчитано', exact: true });
  const observations = page.getByRole('button', { name: 'Наблюдения и цель', exact: true });
  await expectCoachButton(observations);
  await expectCoachButton(button);
  expect(await contrastRatio(page.locator('.coach-record-badge').first())).toBeGreaterThanOrEqual(4.5);
  expect(await contrastRatio(page.locator('.coach-comparison-head'))).toBeGreaterThanOrEqual(4.5);
  const position = await observations.boundingBox();
  await page.screenshot({ path: 'test-results/hangar-coach-buttons-light.png', animations: 'disabled' });
  const background = await button.evaluate(node => getComputedStyle(node).backgroundColor);
  await button.hover();
  await expect(button).not.toHaveCSS('background-color', background);
  expect(await contrastRatio(button)).toBeGreaterThanOrEqual(4.5);
  await page.mouse.move(0, 0);
  await button.focus();
  await expect(button).toBeFocused();
  await expect(button).not.toHaveCSS('outline-style', 'none');
  expect(await contrastRatio(button)).toBeGreaterThanOrEqual(4.5);
  await button.press('Enter');
  await expect(page.locator('#coach-explanation')).toBeVisible();
  await expectCoachButton(page.getByRole('button', { name: 'Скрыть пояснение', exact: true }));
  await observations.click();
  await page.mouse.move(0, 0);
  const back = page.getByRole('button', { name: 'К сравнению', exact: true });
  await expectCoachButton(back);
  expect(await back.boundingBox()).toEqual(position);
});

for (const theme of ['hangar', 'slate'] as const) {
  test('Coach actions stand out before hover in ' + theme, async ({ page }) => {
    await nativeHost(page, { theme });
    await page.getByRole('button', { name: 'Разобрать последнюю машину' }).click();
    await page.mouse.move(0, 0);
    for (const name of ['Наблюдения и цель', 'Как рассчитано']) {
      await expectCoachButton(page.getByRole('button', { name, exact: true }));
    }
  });
}

test('hints explain periods, stay inside the panel and never consume a click', async ({ page }) => {
  await nativeHost(page, { theme: 'light' });
  const hint = page.getByRole('tooltip');
  const panel = page.locator('.panel');
  const period = page.getByRole('button', { name: '10 боёв', exact: true });
  const count = await page.getByTestId('battle-count').textContent();
  await period.hover();
  await expect(hint).toContainText('20 боёв');
  await expect(hint).toContainText('с предыдущими 10');
  await expect(period).toHaveAttribute('aria-describedby', 'control-hint');
  await expect(hint).toHaveCSS('pointer-events', 'none');
  expect(await contrastRatio(hint)).toBeGreaterThanOrEqual(4.5);
  await page.screenshot({ path: 'test-results/hangar-hint.png', animations: 'disabled' });
  await page.mouse.move(0, 0);
  await expect(hint).toBeHidden();
  await expect(period).not.toHaveAttribute('aria-describedby', 'control-hint');
  for (const name of ['Закрыть панель', 'Прокрутить вниз', 'Выбрать танк']) {
    const button = page.getByRole('button', { name, exact: true });
    await button.hover();
    await expect(hint).toBeVisible();
    const box = (await panel.boundingBox())!;
    const tip = (await hint.boundingBox())!;
    const anchor = (await button.boundingBox())!;
    expect(tip.x).toBeGreaterThanOrEqual(box.x);
    expect(tip.x + tip.width).toBeLessThanOrEqual(box.x + box.width);
    expect(tip.y).toBeGreaterThanOrEqual(box.y);
    expect(tip.y + tip.height).toBeLessThanOrEqual(box.y + box.height);
    expect(tip.y + tip.height <= anchor.y || tip.y >= anchor.y + anchor.height).toBeTruthy();
  }
  await expect(page.getByTestId('battle-count')).toHaveText(count!);
  await page.locator('.picker-trigger .picker-label').click();
  await expect(hint).toBeHidden();
  await expect(page.getByRole('listbox')).toBeVisible();
});

test('keyboard hints dismiss before the panel and disabled buttons explain their state', async ({ page }) => {
  await nativeHost(page);
  const hint = page.getByRole('tooltip');
  const history = page.getByRole('button', { name: 'История боёв', exact: true });
  await page.getByRole('button', { name: 'Динамика и цели', exact: true }).focus();
  await page.keyboard.press('Tab');
  await expect(history).toBeFocused();
  await expect(hint).toContainText('конкретный бой');
  await page.keyboard.press('Escape');
  await expect(hint).toBeHidden();
  await expect(history).toBeFocused();
  await page.keyboard.press('Enter');
  const back = page.getByRole('button', { name: 'Предыдущая страница боёв' });
  await expect(back).toBeDisabled();
  await back.hover();
  await expect(hint).toContainText('на первой странице');
  await page.locator('#panel-content').dispatchEvent('scroll');
  await expect(hint).toBeHidden();
});

test('each section and its chart and filter controls have non-empty help text', async ({ page }) => {
  await nativeHost(page);
  const tabs = page.locator('.section-tabs button');
  expect(await tabs.count()).toBe(7);
  for (const tab of await tabs.all()) {
    await tab.click();
    await expect(page.locator('.screen-content')).toBeVisible();
    const missing = await page.locator('button, [role="button"], input').evaluateAll(controls =>
      controls.filter(el => !el.getAttribute('data-hint')?.trim() || el.hasAttribute('title')).map(el => el.outerHTML));
    expect(missing).toEqual([]);
  }
});

test('last vehicle hint uses that vehicle’s count and the selected window', async ({ page }) => {
  await nativeHost(page);
  await page.getByRole('button', { name: '100 боёв', exact: true }).click();
  const coach = page.getByRole('button', { name: 'Разобрать последнюю машину' });
  await coach.hover();
  const hint = page.getByRole('tooltip');
  await expect(hint).toContainText('из 200 боёв');
  const text = await hint.innerText();
  await coach.click();
  const count = await page.getByTestId('battle-count').innerText();
  expect(text).toContain('записано ' + count + ' из 200');
});

test('history accepts consecutive Enter searches and typing without a mouse click', async ({ page }) => {
  await nativeHost(page, { theme: 'light' });
  await page.getByRole('button', { name: 'История боёв', exact: true }).click();
  const field = page.getByRole('searchbox', { name: 'Поиск по всей истории' });
  const searches: string[] = [];
  page.on('request', request => {
    const url = new URL(request.url());
    if (url.pathname === '/api/snapshot') searches.push(url.searchParams.get('history_query') || '');
  });
  // Only the first fill may focus the field. Locator.press would hide a lost focus.
  await field.fill('ничья');
  async function enter() {
    const response = page.waitForResponse(res => new URL(res.url()).pathname === '/api/snapshot');
    await page.keyboard.press('Enter');
    await response;
    await expect(page.locator('.panel')).toHaveAttribute('aria-busy', 'false');
    await expect(field).toBeFocused({ timeout: 2000 });
    await expect(page.getByRole('tooltip')).toBeHidden();
  }
  await enter();
  await expect(page.locator('.history-scroll .col-result').first()).toHaveText('Ничья');
  await enter();
  await page.keyboard.press('Control+a');
  await page.keyboard.insertText('ПОБЕДА');
  await enter();
  await expect(page.locator('.history-scroll .col-result').first()).toHaveText('Победа');
  await page.keyboard.press('Control+a');
  await page.keyboard.insertText('zzzz999');
  await enter();
  await expect(page.locator('.history-no-results')).toBeVisible();
  expect(searches).toEqual(['ничья', 'ничья', 'ПОБЕДА', 'zzzz999']);
});

test('history shows search examples and respects focus moved while results load', async ({ page }) => {
  await nativeHost(page, { theme: 'light' });
  await page.getByRole('button', { name: 'История боёв', exact: true }).click();
  const field = page.getByRole('searchbox', { name: 'Поиск по всей истории' });
  const tip = page.getByRole('tooltip');
  await field.hover();
  await expect(tip).toContainText('«Т-34» или «Степи»');
  await expect(tip).toContainText('«победа», «ничья» или «поражение»');
  await expect(tip).toContainText('Enter или «Найти»');
  await page.screenshot({ path: 'test-results/hangar-history-hint.png', animations: 'disabled' });
  await page.mouse.move(0, 0);
  await field.fill('ничья');
  const close = page.getByRole('button', { name: 'Закрыть панель' });
  let resume!: () => void;
  const gate = new Promise<void>(resolve => { resume = resolve; });
  await page.route('**/api/snapshot?*', async route => { await gate; await route.continue(); }, { times: 1 });
  try {
    await page.keyboard.press('Enter');
    await expect(page.locator('.loading-state')).toBeVisible();
    await expect(page.getByRole('table')).toHaveCount(0);
    await close.focus();
  } finally { resume(); }
  await expect(field).toBeVisible();
  await expect(close).toBeFocused();
});
