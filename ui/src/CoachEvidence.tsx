import { Button } from './Button';
import { useState } from 'react';
import { Coach, DamageScenario, GoalDefinition } from './contracts';
import { formatNumber, signed } from './format';

const observationLabels = { damage_average: 'Средний урон', damage_median: 'Медиана урона', damage_spread: 'Разброс урона (IQR)', net_credits: 'Итог кредитов за бой' };

function difference(value: number): string {
  return value === 0 ? 'тот же с точностью до 0,1' : (value > 0 ? 'выше на ' : 'ниже на ') + formatNumber(Math.abs(value), 1);
}

function Scenario({ label, result }: { label: string; result: DamageScenario }) {
  return <div>
    <span>{label + ' (' + formatNumber(result.damage) + ')'}</span>
    <strong>{formatNumber(result.remaining_avg, 1)}</strong>
    <span>{difference(result.delta)}</span>
  </div>;
}

function DamageImpact({ coach }: { coach: Coach }) {
  const { impact, comparison, records, window } = coach;
  const [focus, setFocus] = useState<'highest' | 'lowest'>('highest');
  if (!impact || records.current_window_avg === null) return null;
  const { highest, lowest } = impact;
  const selected = impact[focus];
  const high = focus === 'highest';
  return <section className="consistency-card damage-impact" aria-label="Влияние одного боя">
    <div className="section-heading"><h3>Как один бой меняет средний урон</h3><span className="small muted">Расчёт без изменения истории</span></div>
    <div className="consistency-values">
      <div><span>{'Последние ' + window + ' боёв'}</span><strong>{formatNumber(records.current_window_avg, 1)}</strong><span>Все результаты</span></div>
      <Scenario label="Без одного максимума" result={highest} />
      <Scenario label="Без одного минимума" result={lowest} />
    </div>
    {comparison && selected.vs_previous !== null ?
      <div className="impact-comparison">
        <div className="insight-switch" role="group" aria-label="Что пропустить в обеих сериях">
          <Button type="button" aria-pressed={high} className={high ? 'active' : ''} hint="Сравнит серии, пропустив в каждой по одному бою с наибольшим уроном. Все бои останутся в истории." onClick={() => setFocus('highest')}>Без максимума</Button>
          <Button type="button" aria-pressed={!high} className={!high ? 'active' : ''} hint="Сравнит серии, пропустив в каждой по одному бою с наименьшим уроном. Нулевой урон тоже учитывается." onClick={() => setFocus('lowest')}>Без минимума</Button>
        </div>
        <p aria-live="polite">{'По сравнению с прошлой серией средний урон ' + difference(comparison.delta) +
          '. Если в каждой серии пропустить один бой с ' + (high ? 'наибольшим' : 'наименьшим') + ' уроном, средний урон ' + difference(selected.vs_previous) + '.'}</p>
      </div> :
      <p>{'В расчёт без одного результата входит ' + (window - 1) + ' боёв. Для сравнения с предыдущей серией нужны два полных периода.'}</p>}
  </section>;
}

export function CoachEvidence({ coach, onSaveGoal, busy = false }: { coach: Coach; onSaveGoal?: (goal: GoalDefinition) => void; busy?: boolean }) {
  const [confirm, setConfirm] = useState(false);
  const consistency = coach.consistency;
  const suggestion = coach.goal_suggestions?.[0];
  return <div className="coach-evidence-view" aria-label="Наблюдения по результатам">
    {coach.impact && <DamageImpact coach={coach} />}
    {coach.observations && coach.observations.length > 0 && <div className="observation-grid">
      {coach.observations.map(item => <article className="observation-card" key={item.kind}><span>{observationLabels[item.kind]}</span><strong>{formatNumber(item.current, 1)}</strong>
        <p>{item.previous === null ? 'Текущее окно' : 'Ранее ' + formatNumber(item.previous, 1) + ' · разница ' + signed(item.delta)}</p>
        <small>{item.samples + '/' + item.window + ' известных боёв' + (item.previous === null ? '' : ' · ранее ' + item.previous_samples + '/' + item.window)}</small></article>)}
    </div>}
    {consistency && <section className="consistency-card" aria-label="Разброс урона">
      <div className="section-heading"><h3>Насколько различаются результаты</h3><span className="small muted">{consistency.samples + '/' + consistency.required + ' известных боёв'}</span></div>
      {consistency.status === 'ready' ? <><div className="consistency-values"><div><span>Средние 50% результатов</span><strong>{formatNumber(consistency.lower_quartile, 1) + ' — ' + formatNumber(consistency.upper_quartile, 1)}</strong></div>
        <div><span>Размах этой половины, IQR</span><strong>{formatNumber(consistency.interquartile_range, 1)}</strong></div><div><span>Медианное отклонение, MAD</span><strong>{formatNumber(consistency.median_absolute_deviation, 1)}</strong></div></div>
        <p>Медиана урона: {formatNumber(consistency.median, 1)}. IQR описывает середину распределения; MAD — типичное расстояние от медианы. Меньший разброс не означает лучший результат.</p></>
        : <p>{consistency.status === 'not_comparable' ? 'Для этой выборки разброс не интерпретируется: техника или условия сравнения не определены достаточно надёжно.' : 'Для разброса нужно полное окно известного урона. Пропуски не заменяются нулями.'}</p>}
    </section>}
    {!coach.impact && (!coach.observations || coach.observations.length === 0) && <p className="coach-observation-empty">Новых числовых наблюдений пока нет. Недостаток данных — ограничение выборки, а не оценка вашей игры.</p>}
    {suggestion && <section className="goal-suggestion" aria-label="Ориентир личной цели"><div><span className="eyebrow">ОРИЕНТИР, КОТОРЫЙ МОЖНО ИЗМЕНИТЬ</span><h3>{formatNumber(suggestion.target_avg_damage) + ' среднего урона за ' + suggestion.window + ' боёв'}</h3>
      <p>{'Основа: ' + formatNumber(suggestion.baseline_avg_damage, 1) + ' в ' + suggestion.samples + ' известных боях. Прибавка 5%, округление вверх до 50. Это простая эвристика, не прогноз успеха.'}</p></div>
      {onSaveGoal ? !confirm ? <Button type="button" disabled={busy} hint="Откроет запрос на подтверждение. Текущая цель пока сохранится." onClick={() => setConfirm(true)}>Рассмотреть цель</Button>
        : <div className="goal-confirmation" role="group" aria-label="Подтверждение предлагаемой цели"><p>Сохранить этот ориентир для выбранной машины? Цель с таким же окном будет заменена.</p><div>
          <Button type="button" className="primary-button" disabled={busy} hint="Сохранит предложенный средний урон. Прежняя цель для этой машины и той же длины серии будет заменена." onClick={() => { onSaveGoal({ vehicle: suggestion.vehicle, window: suggestion.window, target_avg_damage: suggestion.target_avg_damage }); setConfirm(false); }}>Сохранить эту цель</Button>
          <Button type="button" disabled={busy} hint="Отменит сохранение. Ваши цели останутся прежними." onClick={() => setConfirm(false)}>Отмена</Button></div></div>
        : <p className="muted small">Этот источник доступен только для чтения. Цель не сохранена.</p>}
    </section>}
    <p className="chart-footnote">Наблюдения описывают полученные значения. Состав боёв и условия не контролируются; причинные выводы о навыке не делаются.</p>
  </div>;
}
