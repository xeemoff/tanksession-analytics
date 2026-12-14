import type { ButtonHTMLAttributes } from 'react';

// The client Gameface build does not support the :disabled selector.
// Keep native disabled behaviour and expose the same state to compatible CSS.
type ButtonProps = Omit<ButtonHTMLAttributes<HTMLButtonElement>, 'title'> & { hint: string };

export function Button({ hint, className = '', disabled = false, ...props }: ButtonProps) {
  return <button {...props} data-hint={hint} disabled={disabled} className={(className + (disabled ? ' is-disabled' : ' is-enabled')).trim()} />;
}
