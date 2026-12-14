import { Button } from './Button';
import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { createBridge } from './bridge';
import { getMode, Goal, GoalDefinition, DashboardModule, Mode, Selection, Snapshot, WindowSize, BattlePoint } from './contracts';
import { SnapshotController, ViewState } from './controller';
import { CoachCard } from './Coach';
import { vehicleLabel } from './vehicleLabel';
import { PanelSection } from './contracts';
import { OutcomeLabel } from './OutcomeLabel';
import { formatNumber, signed, timeLabel, outcomeLabel } from './format';
import { VehiclePicker } from './VehiclePicker';
import { SettingsView, OperationNotice } from './Workspace';
import { SummaryView } from './SummaryExtras';
import { BattleHistory, type HistoryFilter } from './History';
import { restoreFocus } from './ControlHints';
import { ActivityView, AnalyticsView, EconomyView, FeatureUnavailable } from './Analytics';
import { ReportsView } from './Reports';
import { VehicleCard, VehicleCollection } from './VehicleCards';
import { moduleLabels } from './preferences';
import { bindPanelWheel, GAMEFACE_SCROLL_STEP, handlePanelKey, scrollPanel } from './scroll';
export { formatNumber } from './format';
const SECTIONS: Array<{ id: PanelSection; label: string }> = [
  { id: 'progress', label: 'Прогресс' }, { id: 'dynamics', label: 'Динамика и цели' }, { id: 'history', label: 'История боёв' }, { id: 'summary', label: 'Сводка' },
  { id: 'analytics', label: 'Аналитика' }, { id: 'reports', label: 'Отчёты' }, { id: 'settings', label: 'Настройки' }
];
const sectionHints: Record<PanelSection, string> = {
  progress: 'Покажет ваши результаты и сравнит две серии боёв на одной машине.',
  dynamics: 'Посмотрите, как менялся урон от боя к бою и сколько осталось до личной цели.',
  history: 'Здесь можно найти конкретный бой и посмотреть его результат, опыт и кредиты.',
  summary: 'Покажет итоги по дням и технике, серии побед и результаты отдельных игровых сессий.',
  analytics: 'Узнайте, на каких картах вы играли, как менялись результаты и сколько кредитов приносила техника.',
  reports: 'Соберёт итоги за 7 дней, 30 дней или всю сохранённую историю.',
  settings: 'Здесь можно изменить вид панели, задать цель и сохранить бои в файл CSV.'
};
const moduleHints: Record<DashboardModule, string> = {
  metrics: 'Покажет число боёв, долю побед и средний урон.',
  coach: 'Сравните средний урон в двух сериях боёв на одной машине.',
  vehicle: 'Откроет карточку выбранной машины или список доступной техники.',
  chart: 'Посмотрите урон за каждый бой или среднее за несколько боёв подряд.',
  goals: 'Покажет, как близко вы подошли к своей цели по среднему урону.',
  activity: 'Покажет, в какие дни и часы приходили результаты боёв.',
  economy: 'Покажет, сколько кредитов вы получили и сколько осталось после расходов.',
  reports: 'Покажет краткий отчёт за выбранный срок.'
};
const PAGE_SIZE = 5;

const goalLabels: Record<Goal['status'], string> = {
  no_data: 'Ожидаем результаты', in_progress: 'Набираем серию', insufficient_data: 'Недостаточно данных',
  identity_ambiguous: 'Техника не определена однозначно',
  achieved: 'Цель достигнута', not_achieved: 'Цель ещё впереди'
};

function SourceBadge({ mode }: { mode: Mode }) {
  return <span className={'source-badge ' + (mode === 'demo' ? 'source-demo' : '')}>
    <span className="status-dot" />{mode === 'demo' ? 'DEMO · вымышленные данные' : mode === 'local' ? 'Локальная история' : 'Данные текущего аккаунта'}
  </span>;
}


function Metric({ label, value, detail, hint, emphasis = false, testId }: {
  label: string; value: string; detail: string; hint: string; emphasis?: boolean; testId?: string;
}) {
  return <div data-hint={hint} className={'metric-card' + (emphasis ? ' metric-emphasis' : '')}>
    <span className="eyebrow">{label}</span><strong data-testid={testId} className="metric-value">{value}</strong>
    <span className="metric-detail">{detail}</span>
  </div>;
}

export function Trend({ series, windowSize, light = false }: { series: Snapshot['series']; windowSize: WindowSize; light?: boolean }) {
  const [selectedBattle, setSelectedBattle] = useState<number | null>(null);
  const known = series.filter(point => point.avg_damage !== null);
  if (known.length === 0) return <div className="chart-empty">
    <strong>{series.length ? 'В сериях пока мало известных результатов' : 'График появится после ' + windowSize + ' боёв'}</strong>
    <span>Для каждой точки нужен известный урон минимум в 70% боёв окна.</span>
  </div>;
  const values = known.map(point => point.avg_damage as number);
  const min = Math.min(...values);
  const max = Math.max(...values);
  const range = Math.max(100, max - min);
  const lower = Math.max(0, min - range * 0.15);
  const upper = max + range * 0.15;
  // Each point is centred in its own HTML button, including the two end points.
  // The embedded renderer only has to draw the SVG, never route input to it.
  const slotWidth = 720 / series.length;
  const x = (index: number) => (index + 0.5) * slotWidth;
  // Reserve half the selection stroke at both edges, even with 60 samples.
  const selectedRadius = Math.min(7, slotWidth / 2 - 1);
  const ink = light ? '#85500f' : '#ffcf78';
  const surface = light ? '#f6f8ec' : '#1e261f';
  const y = (value: number) => 138 - (value - lower) * (122 / (upper - lower));
  let paths: string[] = [];
  let current = '';
  series.forEach((point, index) => {
    if (point.avg_damage === null) { if (current) paths.push(current); current = ''; return; }
    current += (current ? ' L ' : 'M ') + x(index).toFixed(2) + ' ' + y(point.avg_damage).toFixed(2);
  });
  if (current) paths.push(current);
  const active = known.find(item => item.battle === selectedBattle) || known[known.length - 1];
  const position = known.indexOf(active);
  const previous = known[position - 1];
  const next = known[position + 1];
  const description = (point: Snapshot['series'][number]) => 'Бой ' + point.battle + ' · средний урон ' + formatNumber(point.avg_damage, 1) + ' · известно ' + point.known_damage + '/' + windowSize;
  return <div className="chart-wrap" aria-label={'Скользящий средний урон, окно ' + windowSize + ' боёв'}>
    <div className="chart-range"><span>{'Максимум ' + formatNumber(max, 1)}</span><span>Средний урон</span></div>
    <div className="trend-plot" role="group" aria-label="Динамика среднего урона">
      <svg className="trend-svg" viewBox="0 0 720 150" preserveAspectRatio="none" aria-hidden="true">
        {[16, 77, 138].map(row => <path key={row} d={'M 0 ' + row + ' L 720 ' + row} stroke={light ? '#bac5af' : '#465448'} strokeWidth="1" fill="none" />)}
        {paths.map((path, index) => <path key={index} className="trend-line" d={path} stroke={ink} strokeWidth="3.5" fill="none" />)}
        {series.map((point, index) => {
          if (point.avg_damage === null) return null;
          const selected = point === active;
          return <circle key={point.battle} cx={x(index)} cy={y(point.avg_damage)} r={selected ? selectedRadius : series.length > 36 ? 3 : 5}
            fill={selected ? ink : surface} stroke={selected ? (light ? '#42280a' : '#fff3d0') : ink} strokeWidth={selected ? 2 : 2.5} />;
        })}
      </svg>
      {series.map((point, index) => point.avg_damage === null
        ? <span key={point.battle} className="trend-gap" aria-hidden="true" />
        : <Button key={point.battle} type="button" className="trend-point" data-trend-index={index}
          hint={'Бои ' + (point.battle - windowSize + 1) + '–' + point.battle + '. Средний урон ' + formatNumber(point.avg_damage, 1) + '. Нажмите, чтобы выбрать эту серию.'}
          aria-label={description(point)} aria-pressed={point === active} tabIndex={point === active ? 0 : -1}
          onClick={() => setSelectedBattle(point.battle)} onFocus={() => setSelectedBattle(point.battle)}
          onKeyDown={event => {
            if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return;
            event.preventDefault();
            const step = event.key === 'ArrowRight' ? 1 : -1;
            const target = known[(known.indexOf(point) + step + known.length) % known.length];
            setSelectedBattle(target.battle);
            event.currentTarget.parentElement?.querySelector<HTMLButtonElement>('[data-trend-index="' + series.indexOf(target) + '"]')?.focus();
          }} />)}
    </div>
    <div className="chart-axis"><span>{'Бой ' + series[0].battle}</span><span>{'Минимум ' + formatNumber(min, 1)}</span>
      {series.length > 1 && <span>{'Бой ' + series[series.length - 1].battle}</span>}</div>
    <div className="trend-readout">
      <p className="trend-selection" aria-live="polite" data-testid="trend-detail">{description(active)}</p>
      {known.length > 1 && <div className="trend-controls">
        <Button type="button" aria-label="Предыдущая точка" disabled={!previous} hint={previous ? 'Покажет предыдущее среднее. Пропускает точки без данных.' : 'Выбрана первая доступная точка.'}
          onClick={() => setSelectedBattle(previous.battle)}>Назад</Button>
        <Button type="button" aria-label="Следующая точка" disabled={!next} hint={next ? 'Покажет следующее среднее. Пропускает точки без данных.' : 'Выбрана последняя доступная точка.'}
          onClick={() => setSelectedBattle(next.battle)}>Далее</Button>
      </div>}
    </div>
    <p className="trend-note">{(known.length > 1 ? 'Выберите точку мышью или кнопками «Назад» и «Далее». ' : '') + 'Для расчёта нужен урон минимум в 70% боёв серии.'}</p>
  </div>;
}

export function DamageBars({ points }: { points: BattlePoint[] }) {
  const [selected, setSelected] = useState<number | null>(null);
  if (!points.length) return <div className="chart-empty"><strong>Нет записанных боёв</strong></div>;
  const active = points.find(point => point.battle === selected) || points[points.length - 1];
  const max = Math.max(1, ...points.map(point => point.damage === null ? 0 : point.damage));
  const known = points.some(point => point.damage !== null);
  const damageLabel = (point: BattlePoint) => 'Бой ' + point.battle + ' · ' +
    (point.damage === null ? 'урон неизвестен' : formatNumber(point.damage) + ' урона');
  const description = (point: BattlePoint) => damageLabel(point) + ' · ' + outcomeLabel[point.outcome];
  return <div className="damage-chart">
    <div className="chart-range"><span>{known ? 'Максимум ' + formatNumber(Math.max(...points.map(point => point.damage || 0))) : 'Нет данных'}</span><span>Урон за бой</span></div>
    <div className="damage-bars" role="group" aria-label="Урон отдельных боёв">
      {points.map(point => <Button key={point.battle} type="button" className={'damage-column damage-' + point.outcome + (active.battle === point.battle ? ' selected' : '')}
        aria-label={description(point)} hint={description(point) + '. Выберите столбец, чтобы оставить результат под графиком.'} aria-pressed={active.battle === point.battle} onClick={() => setSelected(point.battle)} onFocus={() => setSelected(point.battle)} onKeyDown={event => {
          if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return;
          event.preventDefault();
          const buttons = Array.from(event.currentTarget.parentElement!.querySelectorAll<HTMLButtonElement>('button'));
          buttons[(buttons.indexOf(event.currentTarget) + (event.key === 'ArrowRight' ? 1 : buttons.length - 1)) % buttons.length]?.focus();
        }}>
        <span className="damage-bar-area">
          {point.damage === null ? <span className={'damage-missing result-' + point.outcome}>—</span> :
            <span className="damage-bar" style={{ height: Math.max(2, Math.round(point.damage / max * 126)) + 'px' }} />}
        </span>
        <span className="damage-bar-number">{points.length <= 12 ? String(point.battle) : ''}</span>
      </Button>)}
    </div>
    <div className="chart-axis"><span>{'Бой ' + points[0].battle}</span><span>{'Бой ' + points[points.length - 1].battle}</span></div>
    <p className="damage-detail" data-testid="damage-detail"><span>{damageLabel(active) + ' ·'}</span><OutcomeLabel outcome={active.outcome} /></p>
    <p className="trend-note">Цвет столбца — исход боя. Ноль показан короткой чертой, пропуск — тире. Нажмите на столбец для подробностей.</p>
  </div>;
}

function DamagePanel({ snapshot }: { snapshot: Snapshot }) {
  const [rolling, setRolling] = useState(false);
  const points = snapshot.insights?.recent_damage;
  return <section className="trend-card">
    <div className="section-heading"><h2>Динамика урона</h2><span className="subtle-tag">{rolling || !points ? 'ОКНО ' + snapshot.selection.window : 'ДО 24 БОЁВ'}</span></div>
    {points && <div className="insight-switch" role="group" aria-label="Вид графика">
      <Button type="button" hint="Покажет до 24 последних боёв. Выберите столбец, чтобы увидеть урон и исход боя." className={!rolling ? 'active' : ''} aria-pressed={!rolling} onClick={() => setRolling(false)}>Урон за бой</Button>
      <Button type="button" hint={'Каждая точка показывает средний урон за последние ' + snapshot.selection.window + ' боёв к этому моменту. Новый бой сдвигает расчёт на один шаг.'} className={rolling ? 'active' : ''} aria-pressed={rolling} onClick={() => setRolling(true)}>Скользящее среднее</Button>
    </div>}
    {!rolling && points ? <DamageBars points={points} /> : <><Trend key={snapshot.selection.vehicle + '/' + snapshot.selection.window} series={snapshot.series} windowSize={snapshot.selection.window} light={snapshot.workspace?.preferences.theme === 'light'} />
      {!snapshot.coach && <Comparison snapshot={snapshot} />}</>}
  </section>;
}

function PendingNotice({ snapshot }: { snapshot: Snapshot }) {
  const pending = snapshot.insights?.pending_count;
  if (pending === null || pending === undefined) return null;
  return <div className={'pending-note' + (pending > 0 ? ' pending-warning' : '')} role="status" data-testid="pending-note"
    data-hint={pending ? 'Мод ещё ждёт данные от игры. Часть этих боёв уже может быть в истории с неполными данными. Счётчик относится ко всему аккаунту.' : 'Сейчас мод не ждёт дополнительных данных по этому аккаунту.'}>
    <span>{'Незакрытые ожидания аккаунта: ' + pending + '.'}</span>
    {pending > 0 && <span>Часть результатов может быть недоступна или неполна; статистика отражает только сохранённые записи.</span>}
  </div>;
}

export function InsightsView({ snapshot }: { snapshot: Snapshot }) {
  const [group, setGroup] = useState<'totals' | 'days' | 'tanks'>('totals');
  const [page, setPage] = useState(0);
  const data = snapshot.insights;
  if (!data) return <div className="chart-empty">Дополнительная сводка недоступна в этой версии источника.</div>;
  const totals = snapshot.summary;
  const rows = group === 'totals' ? [] : data[group];
  const pages = Math.max(1, Math.ceil(rows.length / PAGE_SIZE));
  const current = Math.min(page, pages - 1);
  const streak = data.streak.outcome === null ? '—' :
    data.streak.length + ' · ' + outcomeLabel[data.streak.outcome];
  return <section className="insights-section">
    {group === 'totals' && <div className="insight-cards">
      <div className="insight-card"><span>ИСХОДЫ БОЁВ</span>
        <strong className="outcome-tally" data-testid="outcome-tally">{totals.wins + ' П / ' + totals.losses + ' Пор / ' + totals.draws + ' Н'}</strong>
        <p>{'Победы / поражения / ничьи. Неизвестно: ' + (totals.battles - totals.known_outcomes)}</p></div>
      <div className="insight-card"><span>ПОСЛЕДНЯЯ СЕРИЯ</span><strong data-testid="streak-value">{streak}</strong><p>Только последовательность сохранённых боёв.</p></div>
      <div className="insight-card"><span>СРЕДНЯЯ ПОМОЩЬ</span><strong>{formatNumber(data.assistance_radio.average) + ' / ' + formatNumber(data.assistance_track.average)}</strong>
        <p>{'Разведка / гусеница. Известно: ' + data.assistance_radio.samples + ' / ' + data.assistance_track.samples + ' боёв.'}</p></div>
    </div>}
    <div className="section-heading"><h2>Сводка по выборке</h2><span className="subtle-tag">ПО СОХРАНЁННЫМ ДАННЫМ</span></div>
    <div className="insight-switch" role="group" aria-label="Группировка сводки">
      <Button type="button" hint="Покажет исходы боёв, последнюю серию и среднюю помощь союзникам." className={group === 'totals' ? 'active' : ''} aria-pressed={group === 'totals'} onClick={() => { setGroup('totals'); setPage(0); }}>Итоги</Button>
      <Button type="button" hint="Сгруппирует бои по дате получения результата. Видны до 14 последних дней." className={group === 'days' ? 'active' : ''} aria-pressed={group === 'days'} onClick={() => { setGroup('days'); setPage(0); }}>По дням</Button>
      <Button type="button" hint="Покажет до 20 машин, на которых вы провели больше всего записанных боёв." className={group === 'tanks' ? 'active' : ''} aria-pressed={group === 'tanks'} onClick={() => { setGroup('tanks'); setPage(0); }}>По технике</Button>
    </div>
    {group !== 'totals' && <><div className="history-table insight-table" role="table" aria-label="Сводка результатов">
      <div className="history-row history-head" role="row"><span role="columnheader" className="insight-label">{group === 'days' ? 'Дата получения' : 'Техника'}</span><span role="columnheader">Бои</span><span role="columnheader">Победы</span><span role="columnheader">Поражения</span><span role="columnheader">Ничьи</span><span role="columnheader">Побед, %</span><span role="columnheader">Ср. урон</span></div>
      {rows.slice(current * PAGE_SIZE, (current + 1) * PAGE_SIZE).map(row => <div key={row.label} className="history-row" role="row">
        <span role="cell" className="insight-label">{group === 'days' ? row.label : vehicleLabel(row.label, row.vehicle_label)}</span>
        <span role="cell">{row.summary.battles}</span><span role="cell" className="result-win">{row.summary.wins}</span><span role="cell" className="result-loss">{row.summary.losses}</span><span role="cell" className="result-draw">{row.summary.draws}</span>
        <span role="cell">{formatNumber(row.summary.win_rate, 1)}</span><span role="cell">{formatNumber(row.summary.avg_damage)}</span>
      </div>)}
    </div>
    <div className="page-controls"><Button type="button" hint={current === 0 ? 'Вы уже на первой странице сводки.' : 'Покажет предыдущую страницу сводки.'} aria-label="Предыдущая страница сводки" disabled={current === 0} onClick={() => setPage(current - 1)}>Назад</Button>
      <span>{String(current + 1) + ' / ' + pages}</span><Button type="button" hint={current + 1 >= pages ? 'Вы уже на последней странице сводки.' : 'Покажет следующую страницу сводки.'} aria-label="Следующая страница сводки" disabled={current + 1 >= pages} onClick={() => setPage(current + 1)}>Далее</Button></div></>}
    <p className="trend-note">{group === 'days' ? 'До 14 последних дней по местному времени получения результатов, не начала боя.' : group === 'tanks' ? 'До 20 машин с наибольшим числом записанных боёв.' : 'Итоги относятся к выбранной технике и сохранённой истории.'} Процент побед — среди известных исходов, средний урон — среди известных значений.</p>
  </section>;
}

function GoalCard({ goals, selected, editable = false }: { goals: Goal[]; selected: string; editable?: boolean }) {
  const [index, setIndex] = useState(0);
  const available = selected ? goals.filter(item => item.vehicle === selected) : goals;
  const current = Math.min(index, Math.max(0, available.length - 1));
  const goal = available[current];
  if (!goal) return <section className="goal-card">
    <div className="section-heading"><h2>Личная цель</h2><span className="subtle-tag">ПО ТЕХНИКЕ</span></div>
    <div className="goal-empty"><span className="target-symbol">◎</span><strong>Цель пока не задана</strong><p>{editable ? 'Откройте «Настройки» → «Цели» и задайте средний урон для своей машины.' : 'Добавьте цель по среднему урону в локальный файл goals.json.'}</p></div>
  </section>;
  const achieved = goal.status === 'achieved';
  const ambiguous = goal.status === 'identity_ambiguous';
  const complete = goal.battles === goal.window && goal.known_damage === goal.window;
  // Ten integer results have an exact one-decimal mean even on legacy hosts.
  const total = goal.damage_total ?? (complete && goal.window === 10 && goal.avg_damage !== null
    ? Math.round(goal.avg_damage * 10) : null);
  const average = total === null ? goal.avg_damage : total / goal.window;
  const required = goal.target * goal.window;
  const extra = achieved && complete && total !== null ? Math.max(0, total - required) : 0;
  const hundredths = extra * 10000 / required;
  const bonus = extra === 0 ? '' : hundredths < 1 ? 'менее 0,01%' : '+' + formatNumber(Math.round(hundredths) / 100, 2) + '%';
  const percent = average === null ? 0 : Math.min(100, average * 100 / goal.target);
  const valueLabel = formatNumber(average, 3).replace(/0+$/, '').replace(/,$/, '');
  return <section className="goal-card">
    <div className="section-heading"><h2>Личная цель</h2><span className="subtle-tag">{goal.window + ' БОЁВ'}</span></div>
    {available.length > 1 && <div className="page-controls goal-navigation"><Button type="button" hint={current === 0 ? 'Это первая цель в списке.' : 'Покажет прогресс по предыдущей цели.'} aria-label="Предыдущая цель" disabled={current === 0} onClick={() => setIndex(current - 1)}>Назад</Button><span>{String(current + 1) + ' / ' + available.length}</span><Button type="button" hint={current + 1 >= available.length ? 'Это последняя цель в списке.' : 'Покажет прогресс по следующей цели.'} aria-label="Следующая цель" disabled={current + 1 >= available.length} onClick={() => setIndex(current + 1)}>Далее</Button></div>}
    <div className="goal-vehicle"><span className="target-symbol">◎</span><strong>{vehicleLabel(goal.vehicle, goal.vehicle_label)}</strong></div>
    <div className="goal-values"><strong>{valueLabel}</strong><span>{'/ ' + formatNumber(goal.target)}</span></div>
    <span className="small muted">средний урон за серию</span>
    {!ambiguous && average !== null && <div className="progress-track" role="progressbar"
      aria-valuenow={Math.floor(percent * 100) / 100} aria-valuemin={0} aria-valuemax={100} aria-label="Прогресс среднего урона"
      aria-valuetext={goalLabels[goal.status] + '. ' + valueLabel + ' из ' + formatNumber(goal.target) + (bonus ? '. Сверх цели ' + bonus : '')}>
      <div className={'progress-fill' + (achieved ? ' progress-done' : '')} style={{ width: percent + '%' }} />
    </div>}
    <div className="goal-status"><span className={achieved ? 'positive' : 'muted'}>{goalLabels[goal.status]}</span><span>{goal.battles + '/' + goal.window}</span></div>
    {bonus && <div className="goal-excess" data-testid="goal-excess"
      data-hint="Насколько средний урон превысил цель. Считаем по сумме урона за полную серию до округления среднего.">
      <span>Сверх цели</span><strong>{bonus}</strong>
    </div>}
    <p className="tiny muted">{'Урон известен в ' + goal.known_damage + ' боях. ' + (ambiguous ? 'Старая история сохранена. Для цели выберите машину с подтверждённым идентификатором.' : complete ? 'Вся серия учтена.' : 'Для достижения нужен известный урон во всей серии.')}</p>
  </section>;
}

function Comparison({ snapshot }: { snapshot: Snapshot }) {
  if (snapshot.coach?.status === 'identity_ambiguous' || snapshot.sessions?.comparison.status === 'identity_ambiguous') {
    return <div className="comparison-note" role="status"><span className="note-marker">i</span>
      <span>Название связано с разной техникой. Для сравнения выберите машину с подтверждённым идентификатором. Старая история сохранена.</span></div>;
  }
  const comparison = snapshot.comparison;
  if (!comparison.enough_previous) {
    const remaining = Math.max(0, comparison.window * 2 - snapshot.summary.battles);
    return <div className="comparison-note"><span className="note-marker">i</span>
      <span>Для сравнения двух периодов нужно ещё <strong>{remaining} боёв</strong> в этой выборке.</span></div>;
  }
  return <div className="comparison-row">
    <span className="muted">К предыдущим {comparison.window} боям</span>
    <span><span className="comparison-label">Урон</span><strong className={comparison.damage_delta !== null && comparison.damage_delta >= 0 ? 'positive' : 'negative'}>{signed(comparison.damage_delta)}</strong></span>
    <span><span className="comparison-label">Победы</span><strong className={comparison.win_rate_delta_pp !== null && comparison.win_rate_delta_pp >= 0 ? 'positive' : 'negative'}>{signed(comparison.win_rate_delta_pp, ' п. п.')}</strong></span>
  </div>;
}


function ProgressDashboard({ snapshot, onSelectVehicle, onSaveGoal, busy }: { snapshot: Snapshot; onSelectVehicle?: (vehicle: string) => void; onSaveGoal?: (goal: GoalDefinition) => void; busy: boolean }) {
  const modules: DashboardModule[] = snapshot.workspace?.preferences.modules || ['metrics', 'coach'];
  const panels: DashboardModule[] = modules.filter(item => item !== 'metrics');
  const [active, setActive] = useState<DashboardModule>(panels[0] || 'metrics');
  const current = panels.includes(active) ? active : panels[0];
  const summary = snapshot.summary;
  const latest = snapshot.history[0];
  const latestCount = latest && snapshot.vehicles.find(item => item.name === latest.vehicle)?.battles;
  const vehicle = snapshot.vehicles.find(item => item.name === (snapshot.selection.vehicle || snapshot.coach?.vehicle));
  return <section className="progress-dashboard" aria-label="Личная панель">
    {modules.includes('metrics') && <div className="metrics-row">
      <Metric hint="Все сохранённые бои на выбранной технике. Кнопки 10, 30 и 100 меняют только длину сравниваемых серий и расчёт на графике." label="БОЁВ В ВЫБОРКЕ" value={formatNumber(summary.battles)} detail="По выбранной технике" testId="battle-count" />
      <Metric hint="Число побед делится на число боёв с известным исходом. Ничьи входят в общее число боёв." label="ПОБЕДЫ" value={summary.win_rate === null ? '—' : formatNumber(summary.win_rate, 1) + '%'} detail={summary.wins + ' побед · ' + summary.losses + ' пораж. · ' + summary.draws + ' ничьих'} testId="win-rate" />
      <Metric hint="Складываем известный урон и делим на число боёв с такими данными. Бои с нулевым уроном тоже учитываются." label="СРЕДНИЙ УРОН" value={formatNumber(summary.avg_damage)} detail={'Известен в ' + summary.damage_samples + ' из ' + summary.battles + ' боёв'} emphasis testId="average-damage" />
    </div>}
    {panels.length > 1 && <div className="dashboard-module-tabs insight-switch" role="group" aria-label="Модули личной панели">{panels.map(item => <Button hint={moduleHints[item]} key={item} type="button" aria-pressed={current === item} className={current === item ? 'active' : ''} onClick={() => setActive(item)}>{moduleLabels[item]}</Button>)}</div>}
    {current && <div className="dashboard-panel" key={current}>
      {current === 'coach' ? snapshot.coach ? <CoachCard coach={snapshot.coach} latestVehicle={latest?.vehicle} latestVehicleLabel={latest?.vehicle_label} latestCount={latestCount} onSelectVehicle={onSelectVehicle} onSaveGoal={onSaveGoal} busy={busy} /> : <FeatureUnavailable name="Разбор прогресса" />
        : current === 'vehicle' ? vehicle ? <VehicleCard vehicle={vehicle} selected /> : <VehicleCollection snapshot={snapshot} onSelect={onSelectVehicle} />
          : current === 'chart' ? <DamagePanel snapshot={snapshot} />
            : current === 'goals' ? <GoalCard goals={snapshot.goals} selected={snapshot.selection.vehicle} editable={!!snapshot.workspace?.can_edit} />
              : current === 'activity' ? <ActivityView snapshot={snapshot} />
                : current === 'economy' ? <EconomyView snapshot={snapshot} compact /> : <ReportsView snapshot={snapshot} compact />}
    </div>}
  </section>;
}

export function SnapshotView({ snapshot, onSelectVehicle, onPage, onHistoryFilter, onSaveGoal, section = 'all', busy = false }: {
  snapshot: Snapshot; onSelectVehicle?: (vehicle: string) => void; onPage?: (page: number) => void; section?: PanelSection | 'all'; busy?: boolean;
  onHistoryFilter?: HistoryFilter; onSaveGoal?: (goal: GoalDefinition) => void;
}) {
  if (snapshot.status === 'account_unavailable') return <div className="empty-state" role="status"><span className="large-symbol">◎</span><h2>Аккаунт ещё не определён</h2><p>Данные появятся после входа в ангар. История других аккаунтов здесь не отображается.</p></div>;
  if (snapshot.status === 'empty') return <div className="empty-state" role="status"><span className="large-symbol">＋</span><h2>В этой выборке ещё нет боёв</h2><p>Завершите бой или выберите другую технику. История обновляется по полученным результатам.</p></div>;
  const quality = snapshot.quality;
  return <>
    {(section === 'all' || section === 'progress') && <ProgressDashboard snapshot={snapshot} onSelectVehicle={onSelectVehicle} onSaveGoal={onSaveGoal} busy={busy} />}
    {(section === 'all' || section === 'dynamics') && <div className="analysis-row">
      <DamagePanel snapshot={snapshot} />
      <GoalCard goals={snapshot.goals} selected={snapshot.selection.vehicle} editable={!!snapshot.workspace?.can_edit} />
    </div>}
    {section === 'summary' && <SummaryView snapshot={snapshot}><InsightsView snapshot={snapshot} /></SummaryView>}
    {section === 'analytics' && <AnalyticsView snapshot={snapshot} onSelectVehicle={onSelectVehicle} />}
    {section === 'reports' && <ReportsView snapshot={snapshot} />}
    {(section === 'all' || section === 'history') && <><BattleHistory snapshot={snapshot} onPage={onPage} onFilter={onHistoryFilter} busy={busy} />
    <div className="quality-line"><span className="quality-icon">◈</span><span>
      {quality.incomplete_records === 0 ? 'Основные показатели всех боёв известны.' : 'Неполных результатов: ' + quality.incomplete_records + '. Пропуски не считаются нулём.'}
      {quality.invalid_records > 0 ? ' Отклонённых записей: ' + quality.invalid_records + '.' : ''}
      {quality.conflicts > 0 ? ' Конфликтов: ' + quality.conflicts + '.' : ''}
    </span></div></>}
  </>;
}

export default function App() {
  const mode = getMode(window.location.search);
  const [state, setState] = useState<ViewState>({ phase: 'connecting', snapshot: null, selection: { vehicle: '', window: 10 }, message: '' });
  const [generation, setGeneration] = useState(0);
  const [section, setSection] = useState<PanelSection>('progress');
  const control = useRef<SnapshotController | null>(null);
  const panelContent = useRef<HTMLDivElement | null>(null);
  // A read deliberately unmounts the previous account's results, including its input.
  // Remember only keyboard intent, never a query or an old snapshot.
  const resumeSearch = useRef(false);
  useLayoutEffect(() => {
    if (!resumeSearch.current || state.phase === 'loading') return;
    resumeSearch.current = false;
    if (state.phase !== 'ready' || section !== 'history') return;
    if (document.activeElement && document.activeElement !== document.body) return;
    const input = panelContent.current?.querySelector<HTMLInputElement>('#history-query');
    if (input) restoreFocus(input);
  }, [section, state]);
  useEffect(() => {
    let restored = false;
    const instance = new SnapshotController(createBridge(), next => {
      if (next.snapshot?.status === 'account_unavailable') {
        restored = false;
        setSection('progress');
      } else if (!restored && next.snapshot?.workspace) {
        restored = true;
        setSection(next.snapshot.workspace.preferences.tab);
      }
      setState(next);
    });
    control.current = instance;
    setState(instance.state);
    instance.start();
    return () => { instance.dispose(); control.current = null; };
  }, [generation]);
  useEffect(() => {
    const key = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && state.phase !== 'closed') { event.preventDefault(); control.current?.close(); }
    };
    window.addEventListener('keydown', key);
    return () => window.removeEventListener('keydown', key);
  }, [state.phase]);
  useEffect(() => {
    if (panelContent.current) return bindPanelWheel(panelContent.current, mode);
  }, [mode, generation, state.phase === 'closed']);
  const choose = (selection: Selection) => control.current?.request({ ...selection, page: 0 });
  const busy = state.phase === 'connecting' || state.phase === 'loading';
  const inactive = state.phase === 'connecting' || state.phase === 'closed';
  if (state.phase === 'closed') return <main className="page"><div className="closed-panel"><span className="brand-mark">TS</span><h1>Панель закрыта</h1>
    {mode !== 'gameface' && <Button hint="Заново откроет панель и загрузит статистику." className="primary-button" type="button" onClick={() => setGeneration(generation + 1)}>Открыть снова</Button>}</div></main>;
  const preferences = state.appearance;
  const theme = preferences?.theme || 'hangar';
  return <main className={'page theme-' + theme}><div className={'panel theme-' + theme + (preferences?.density === 'compact' ? ' density-compact' : '') + (preferences?.contrast === 'high' ? ' contrast-high' : '') + (preferences?.motion === 'reduced' ? ' motion-reduced' : '')} aria-busy={busy}>
    <header className="panel-header"><div className="brand"><span className="brand-mark">TS</span><div><h1>TankSession<span className="brand-sub">ANALYTICS</span></h1><p>История боёв и личный прогресс</p></div></div>
      <div className="header-actions"><SourceBadge mode={mode} /><Button type="button" className="icon-button refresh" hint={busy ? 'Дождитесь загрузки статистики.' : 'Заново прочитает историю боёв и пересчитает статистику с теми же фильтрами.'} aria-label="Обновить статистику" disabled={inactive || busy} onClick={() => control.current?.request()}>Обновить</Button>
        <Button type="button" className="icon-button close" hint={mode === 'gameface' ? 'Закроет статистику и вернёт вас в ангар. Чтобы открыть её снова, нажмите F8.' : 'Закроет панель. История боёв сохранится.'} aria-label="Закрыть панель" onClick={() => control.current?.close()}>×</Button></div></header>
    <div className="panel-content" id="panel-content" ref={panelContent} tabIndex={0} role="region" aria-label="Содержимое статистики" onKeyDown={event => {
      if (event.target !== event.currentTarget) return;
      if (handlePanelKey(event.currentTarget, event.key)) event.preventDefault();
    }}><div className="toolbar"><VehiclePicker vehicles={state.snapshot?.vehicles || []} selected={state.selection.vehicle} disabled={inactive || busy} onSelect={vehicle => choose({ ...state.selection, vehicle })} />
      <div className="period-control"><span className="field-label">ПЕРИОД СРАВНЕНИЯ</span><div className="period-buttons" role="group" aria-label="Размер периода">
        {([10, 30, 100] as WindowSize[]).map(size => <Button hint={'Сравнит урон за последние ' + size + ' боёв с предыдущими ' + size + '. Нужно ' + size * 2 + ' боёв на одной машине. Общий счётчик не изменится.'} key={size} type="button" aria-label={size + ' боёв'} aria-pressed={state.selection.window === size} disabled={inactive || busy}
          className={state.selection.window === size ? 'active' : ''} onClick={() => choose({ ...state.selection, window: size })}>{size + ' боёв'}</Button>)}
      </div></div><span className="local-note"><span className="status-dot" />Данные на вашем компьютере</span></div>
      <div className="section-tabs" role="group" aria-label="Разделы статистики">
        {SECTIONS.map(item => <Button type="button" hint={sectionHints[item.id]} key={item.id} aria-pressed={section === item.id} className={section === item.id ? 'active' : ''} disabled={inactive || busy} onClick={() => {
          setSection(item.id);
          if (item.id !== 'history' && state.selection.page) control.current?.request({ ...state.selection, page: 0 });
        }}>{item.label}</Button>)}
      </div>
      {state.snapshot && (state.phase === 'ready' || state.phase === 'loading') ? <><PendingNotice snapshot={state.snapshot} />
        <OperationNotice snapshot={state.snapshot} />
        <div className="screen-content" key={section}>{section === 'settings' && state.snapshot.status !== 'account_unavailable' ? <SettingsView snapshot={state.snapshot} busy={busy} onCommand={command => control.current?.command(command)} /> :
          <SnapshotView snapshot={state.snapshot} section={section} busy={busy} onPage={page => control.current?.request({ ...state.selection, page })}
            onHistoryFilter={(filter, source) => {
              resumeSearch.current = source === 'enter';
              control.current?.request({ ...state.selection, ...filter, page: 0 });
            }}
            onSaveGoal={state.snapshot.workspace?.can_edit ? goal => control.current?.command({ action: 'save_goal', goal }) : undefined}
            onSelectVehicle={vehicle => choose({ ...state.selection, vehicle })} />}</div>
        {busy && <p className="command-progress" role="status">Сохраняем изменения…</p>}
      </> : state.phase === 'error' ? <div className="empty-state error-state" role="alert">
        <span className="large-symbol">!</span><h2>Данные сейчас недоступны</h2><p>{state.message}</p><Button hint="Ещё раз запросит данные, чтобы открыть панель после ошибки." className="primary-button" type="button" onClick={() => setGeneration(generation + 1)}>Повторить подключение</Button>
      </div> : <div className="empty-state loading-state" role="status"><span className="loading-bar" /><h2>{state.phase === 'connecting' ? 'Подключаем панель' : 'Обновляем статистику'}</h2><p>Показатели появятся после получения данных.</p></div>}
    </div>
    <footer className="panel-footer"><span>{mode === 'demo' ? 'Демонстрация интерфейса · данные вымышлены' : 'Только собственные завершённые бои'}</span>
      {mode === 'gameface' && <div className="panel-scroll-buttons" role="group" aria-label="Прокрутка панели">
        <Button type="button" aria-label="Прокрутить вверх" aria-controls="panel-content" hint="Прокрутит содержимое панели чуть выше. Можно также использовать колесо мыши." onClick={() => { if (panelContent.current) scrollPanel(panelContent.current, -GAMEFACE_SCROLL_STEP * 2); }}>Вверх</Button>
        <Button type="button" aria-label="Прокрутить вниз" aria-controls="panel-content" hint="Прокрутит содержимое панели чуть ниже. Можно также использовать колесо мыши." onClick={() => { if (panelContent.current) scrollPanel(panelContent.current, GAMEFACE_SCROLL_STEP * 2); }}>Вниз</Button>
      </div>}
      <span>{state.snapshot ? 'Обновлено ' + timeLabel(state.snapshot.updated_at) : 'TankSession Analytics'}</span></footer>
  </div></main>;
}
