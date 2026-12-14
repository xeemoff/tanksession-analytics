import assert from 'node:assert/strict';
import test from 'node:test';
import { renderToStaticMarkup } from 'react-dom/server';
import { DamageBars, formatNumber, SnapshotView, Trend } from '../src/App';
import { Goal, parseSnapshot } from '../src/contracts';
import { snapshot } from './helpers';

test('unknown values render as a dash while zero remains a number', () => {
  assert.equal(formatNumber(null), '—');
  assert.equal(formatNumber(0), '0');
  assert.equal(formatNumber(2001.5, 1), '2 001,5');
});
test('the view escapes names and makes incomplete data visible', () => {
  const value = snapshot();
  value.history[0].vehicle = '<script>alert(1)</script>';
  const html = renderToStaticMarkup(<SnapshotView snapshot={value} />);
  assert(!html.includes('<script>'));
  assert(html.includes('&lt;script&gt;'));
  assert(html.includes('Неполных результатов: 2'));
});
test('an unavailable account never renders statistics from a stale payload', () => {
  const value = { ...snapshot(), status: 'account_unavailable' as const };
  const html = renderToStaticMarkup(<SnapshotView snapshot={value} />);
  assert(html.includes('Аккаунт ещё не определён'));
  assert(!html.includes('IS-7'));
  assert(!html.includes('battle-count'));
});
test('the chart preserves gaps instead of connecting unknown damage', () => {
  const html = renderToStaticMarkup(<Trend series={snapshot().series} windowSize={10} />);
  const paths = html.match(/class="trend-line"/g) || [];
  assert.equal(paths.length, 2);
  assert.equal((html.match(/data-trend-index=/g) || []).length, 2);
  assert.doesNotMatch(html, /data-trend-index="1"/);
  assert.match(html, /class="trend-gap"/);
  assert.equal((html.match(/<circle /g) || []).length, 2);
});

test('the selected marker and its stroke fit the final slot of a dense trend', () => {
  const series = Array.from({ length: 60 }, (_, i) => ({ battle: i + 10, avg_damage: 1200, known_damage: 10 }));
  const html = renderToStaticMarkup(<Trend series={series} windowSize={10} />);
  const markers = html.match(/<circle [^>]+>/g) || [];
  assert.equal(markers.length, series.length);
  const last = markers[markers.length - 1];
  const attr = (key: string) => Number(last.match(new RegExp(' ' + key + '="([^"]+)"'))?.[1]);
  assert.equal(attr('cx'), 714);
  assert(attr('cx') + attr('r') + attr('stroke-width') / 2 <= 720);
});

test('single zero damage and unknown damage are visually distinct', () => {
  const html = renderToStaticMarkup(<DamageBars points={[
    { battle: 1, damage: 0, outcome: 'loss' },
    { battle: 2, damage: null, outcome: 'draw' },
    { battle: 3, damage: 900, outcome: 'unknown' }
  ]} />);
  assert(html.includes('height:2px'));
  assert.match(html, /class="damage-missing result-draw">—<\/span>/);
  assert(html.includes('Бой 2 · урон неизвестен · Ничья'));
  assert(html.includes('Бой 3 · 900 урона · Неизвестно'));
  assert(html.includes('0 урона'));
  assert(html.includes('урон неизвестен'));
  assert(html.includes('Поражение'));
});

function renderGoal(patch: Partial<Goal>) {
  const value = snapshot();
  value.goals = [{ vehicle: 'IS-7', target: 1000, window: 10, battles: 10, known_damage: 10,
    avg_damage: 1225.5, status: 'achieved', ...patch }];
  return renderToStaticMarkup(<SnapshotView snapshot={parseSnapshot(value)} section="dynamics" />);
}

test('goal uses the exact window total and caps only the graphic, not the excess', () => {
  const html = renderGoal({ damage_total: 12255 });
  assert.match(html, /1 225,5/);
  assert.match(html, /[+]22,55%/);
  assert.match(html, /aria-valuenow="100"/);
  assert.match(html, /width:100%/);
  assert.match(renderGoal({}), /[+]22,55%/);
  assert.match(renderGoal({ avg_damage: 1016.7, window: 30, battles: 30, known_damage: 30, damage_total: 30500 }), /[+]1,67%/);
  assert.match(renderGoal({ target: 2000, avg_damage: 2000, window: 100, battles: 100, known_damage: 100, damage_total: 200001 }), /менее 0,01%/);
});

test('goal shows no excess for ties, rounded near misses, incomplete and ambiguous series', () => {
  const nearMiss = renderGoal({ status: 'not_achieved', target: 2000, avg_damage: 2000,
    window: 100, known_damage: 100, battles: 100, damage_total: 199996 });
  assert.match(nearMiss, /1 999,96/);
  assert.doesNotMatch(nearMiss, /goal-excess|Цель достигнута/);
  for (const patch of [
    { avg_damage: 1000, damage_total: 10000 }, { avg_damage: 0, status: 'not_achieved', damage_total: 0 },
    { status: 'in_progress', battles: 8, known_damage: 8 },
    { status: 'insufficient_data', known_damage: 9 }, { status: 'identity_ambiguous' },
    { status: 'no_data', avg_damage: null, known_damage: 0, battles: 0 }
  ] as Partial<Goal>[]) assert.doesNotMatch(renderGoal(patch), /goal-excess/);
});

test('exact goal sum must be safe and agree with coverage, verdict, and displayed mean', () => {
  for (const patch of [{ damage_total: -1 }, { damage_total: 12254 }, { damage_total: 12255.5 },
    { damage_total: 12255, status: 'not_achieved' }, { damage_total: 12255, known_damage: 9 },
    { damage_total: Number.MAX_SAFE_INTEGER + 1 }, { target: 0 }] as Partial<Goal>[]) {
    assert.throws(() => renderGoal(patch));
  }
});
