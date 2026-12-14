import { Button } from './Button';
import { useState } from 'react';
import { Coach, GoalDefinition } from './contracts';
import { CoachEvidence } from './CoachEvidence';
import { vehicleLabel } from './vehicleLabel';

function number(value: number | null, digits = 0): string {
  if (value === null) return '—';
  const parts = value.toFixed(digits).split('.');
  return parts[0].replace(/\B(?=(\d{3})+(?!\d))/g, ' ') + (parts.length > 1 ? ',' + parts[1] : '');
}
function delta(value: number): string { return (value > 0 ? '+' : '') + number(value, 1); }

function Records({ coach }: { coach: Coach }) {
  const records = coach.records;
  return <div className="coach-records">
    <div className="coach-record">
      <span className="coach-record-label">Лучший бой в локальной истории</span>
      <div className="coach-record-value"><strong data-testid="coach-best-damage">{number(records.best_damage)}</strong><span>урона</span>
        {records.new_damage_record && <span className="coach-record-badge">Новый рекорд</span>}</div>
      <p>{records.new_damage_record ? 'Последний сохранённый бой превысил прежний максимум: ' + number(records.previous_best_damage) + '.'
        : coach.battles === 1 ? 'Первая запись — точка отсчёта для будущих результатов.'
        : records.latest_damage === null ? 'Урон последнего полученного результата пока неизвестен.'
        : 'Последний сохранённый бой: ' + number(records.latest_damage) + ' урона.'}</p>
    </div>
    <div className="coach-record">
      <span className="coach-record-label">{'Лучшая серия из ' + coach.window + ' боёв'}</span>
      <div className="coach-record-value"><strong data-testid="coach-best-window">{number(records.best_window_avg, 1)}</strong><span>в среднем</span>
        {records.new_window_record && <span className="coach-record-badge">Новый рекорд</span>}</div>
      <p>{records.new_window_record ? 'Текущая серия превысила прежний максимум: ' + number(records.previous_best_window_avg, 1) + '.'
        : records.best_window_avg === null ? 'Нужны ' + coach.window + ' последовательных боёв с известным уроном.'
        : records.current_window_avg === null ? 'Текущая серия ещё не полна или содержит пропуски.'
        : 'Текущая серия: ' + number(records.current_window_avg, 1) + '. Сравниваются все полные серии в истории.'}</p>
    </div>
  </div>;
}

export function CoachCard({ coach, latestVehicle, latestVehicleLabel, latestCount, onSelectVehicle, onSaveGoal, busy = false }: {
  coach: Coach; latestVehicle?: string; latestVehicleLabel?: string; latestCount?: number; onSelectVehicle?: (vehicle: string) => void;
  onSaveGoal?: (goal: GoalDefinition) => void; busy?: boolean;
}) {
  const [explain, setExplain] = useState(false);
  const [evidence, setEvidence] = useState(false);
  const comparison = coach.comparison;
  const choose = coach.status === 'choose_vehicle';
  const ambiguous = coach.status === 'identity_ambiguous';
  const latestHint = latestCount !== undefined && latestCount < coach.required_battles
    ? 'Для сравнения двух серий пока записано ' + latestCount + ' из ' + coach.required_battles + ' боёв.'
    : 'Проверит, можно ли сравнить две серии по ' + coach.window + ' боёв.';
  const evidenceHint = coach.impact
    ? 'Покажет средний урон без одного самого высокого или низкого результата. Здесь же можно посмотреть разброс и доступную цель.'
    : 'Покажет, насколько различаются результаты. Если доступна новая цель, её можно будет выбрать.';
  const positive = comparison !== null && comparison.delta > 0;
  const negative = comparison !== null && comparison.delta < 0;
  return <section className={'coach-card coach-' + coach.status} aria-label="Разбор прогресса" data-testid="coach-card">
    <div className="coach-toolbar">
      <div className="coach-title">
        <h2>{evidence && !choose && !ambiguous ? 'Наблюдения и цель · ' + vehicleLabel(coach.vehicle, coach.vehicle_label) : 'Разбор прогресса'}</h2>
        <span className="subtle-tag">{choose ? 'ОДНА МАШИНА' : ambiguous ? 'ТЕХНИКА НЕ УТОЧНЕНА' : coach.window + ' + ' + coach.window + ' БОЁВ'}</span>
      </div>
      {!choose && !ambiguous && <div className="coach-actions">
        {(coach.consistency || evidence) && <Button type="button" className="coach-action coach-main-action"
          hint={evidence ? 'Вернёт к сравнению серий и личным рекордам этой машины.' : evidenceHint}
          onClick={() => { setEvidence(!evidence); setExplain(false); }}>
          {evidence ? 'К сравнению' : 'Наблюдения и цель'}
        </Button>}
        <Button type="button" className="coach-action"
          hint={explain ? 'Скроет правила расчёта и вернёт к результатам.' : 'Объяснит, какие бои вошли в сравнение и чем средний урон отличается от медианы.'}
          aria-expanded={explain} aria-controls="coach-explanation"
          onClick={() => { setExplain(!explain); setEvidence(false); }}>
          {explain ? 'Скрыть пояснение' : 'Как рассчитано'}
        </Button>
      </div>}
    </div>
    {choose ? <div className="coach-choose">
      <div><strong>Выберите машину для личного сравнения</strong><p>Результаты разной или неизвестной техники не смешиваются. Выберите определённый танк в списке выше.</p></div>
      {latestVehicle && latestVehicle !== 'unknown' && onSelectVehicle && <Button type="button" hint={'Покажет только бои на ' + vehicleLabel(latestVehicle, latestVehicleLabel) + '. ' + latestHint} className="coach-select-button coach-action coach-main-action" onClick={() => onSelectVehicle(latestVehicle)} aria-label="Разобрать последнюю машину">{'Разобрать ' + vehicleLabel(latestVehicle, latestVehicleLabel)}</Button>}
    </div> : ambiguous ? <>
      <div className="coach-scope"><strong>{vehicleLabel(coach.vehicle, coach.vehicle_label)}</strong><span>{coach.battles + ' сохранённых боёв'}</span></div>
      <div className="coach-wait" role="status"><strong>Название связано с разной техникой.</strong>
        <p>Для сравнения выберите машину с подтверждённым идентификатором. Старая история сохранена.</p></div>
    </> : <>
      {!explain && !evidence && <><div className="coach-scope"><strong>{coach.vehicle ? vehicleLabel(coach.vehicle, coach.vehicle_label) : 'Машина ещё не выбрана'}</strong><span>{coach.battles + ' сохранённых боёв'}</span></div>
      {comparison ? <>
        <div className="coach-verdict">
          <strong className={positive ? 'positive' : negative ? 'negative' : ''}>{positive ? 'Средний урон в этой выборке выше' : negative ? 'Средний урон в этой выборке ниже' : 'Средний урон почти не изменился'}</strong>
          <span className={positive ? 'positive' : negative ? 'negative' : 'muted'} data-testid="coach-delta">{delta(comparison.delta) + ' урона' + (comparison.delta_percent !== null ? ' (' + delta(comparison.delta_percent) + '%)' : '')}</span>
        </div>
        <div className="coach-comparison" role="table" aria-label="Сравнение урона двух периодов">
          <div className="coach-comparison-row coach-comparison-head" role="row"><span role="columnheader">Показатель</span><span role="columnheader">{'Предыдущие ' + coach.window}</span><span role="columnheader">{'Последние ' + coach.window}</span><span role="columnheader">Изменение</span></div>
          <div className="coach-comparison-row" role="row"><strong role="rowheader">Средний урон</strong><span role="cell">{number(comparison.previous_avg, 1)}</span><span role="cell">{number(comparison.current_avg, 1)}</span><span role="cell">{delta(comparison.delta)}</span></div>
          <div className="coach-comparison-row" role="row"><strong role="rowheader">Медиана урона</strong><span role="cell">{number(comparison.previous_median, 1)}</span><span role="cell">{number(comparison.current_median, 1)}</span><span role="cell">{delta(comparison.median_delta)}</span></div>
        </div>
        {comparison.delta * comparison.median_delta < 0 && <p className="coach-evidence coach-divergence">Среднее и медиана изменились в разные стороны. По одному среднему нельзя судить обо всей серии.</p>}
        <p className="coach-evidence">{'Два непересекающихся периода. Урон известен в ' + coach.coverage.previous_damage + '/' + coach.window + ' предыдущих и ' + coach.coverage.current_damage + '/' + coach.window + ' последних боёв.'}</p>
      </> : <div className="coach-wait" role="status">
        <strong>{coach.status === 'mixed_modes' ? 'В этих периодах разные типы боёв' : coach.status === 'incomplete' ? 'Для вывода не хватает значений урона' : coach.status === 'empty' ? 'История для сравнения пока пуста' : 'Набираем историю для сравнения'}</strong>
        {coach.status === 'mixed_modes' || coach.status === 'incomplete' ? <p>{coach.status === 'mixed_modes' ? 'Сравнение скрыто: разные известные типы боёв. Рекорды ниже относятся ко всей сохранённой истории машины.' : 'Сравнение появится, когда урон будет известен во всех боях двух периодов.'}</p>
          : <div className="coach-count"><span>Нужно ещё</span><strong data-testid="coach-remaining">{coach.remaining_battles}</strong><span>{'боёв на этой машине (два периода по ' + coach.window + ')'}</span></div>}
        <div className="coach-coverage"><span>{'Последний период: ' + coach.coverage.current_battles + '/' + coach.window + ' · урон известен в ' + coach.coverage.current_damage}</span><span>{'Предыдущий: ' + coach.coverage.previous_battles + '/' + coach.window + ' · урон известен в ' + coach.coverage.previous_damage}</span></div>
      </div>}
      <Records coach={coach} /></>}
      {evidence && <CoachEvidence coach={coach} onSaveGoal={onSaveGoal} busy={busy} />}
      {!explain && <div className="coach-foot"><p>{coach.impact && !evidence ? 'Как один бой меняет средний урон? Откройте «Наблюдения и цель».' : 'По сохранённым боям на этой машине. Карты и условия боёв могут различаться.'}</p></div>}
      {explain && <div id="coach-explanation" className="coach-explanation">
        <p>{'Сравнение: два последовательных периода по ' + coach.window + ' боёв. Нужен известный урон во всех ' + coach.required_battles + ' результатах; пропуски не считаются нулём.'}</p>
        <p>При разных известных типах боёв сравнение скрывается. Неизвестный тип не гарантирует одинаковые условия.</p>
        <p>Среднее учитывает каждый результат; медиана — середина отсортированного ряда. Разница не доказывает изменение навыка.</p>
        <p>{'Рекорды: только сохранённые бои этой машины и полные серии по ' + coach.window + ' боёв. Первая серия и равенство максимуму не являются новым рекордом.'}</p>
        <p>Опыт может учитывать бонусы и не используется в выводах. Порядок определяется временем получения результата.</p>
      </div>}
    </>}
  </section>;
}
