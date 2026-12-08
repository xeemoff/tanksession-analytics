import type { ObservedOutcome } from './contracts';
import { outcomeLabel } from './format';

export function OutcomeLabel({ outcome }: { outcome: string | null }) {
  const result: ObservedOutcome = outcome === 'win' || outcome === 'loss' || outcome === 'draw' ? outcome : 'unknown';
  return <span className={'outcome-label result-' + result}><span className="result-dot" aria-hidden="true" />{outcomeLabel[result]}</span>;
}
