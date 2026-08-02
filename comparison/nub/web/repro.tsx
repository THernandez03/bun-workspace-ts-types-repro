import type { DOMAttributes, FunctionComponent, RefAttributes } from 'react'
import { NavLink } from 'react-router-dom'

// Stands in for any library generic that infers props from a component,
// e.g. styled-components / next-yak. Nothing library-specific about it.
declare function styled<TProps extends object = DOMAttributes<Element> & RefAttributes<Element>>(
  Component: FunctionComponent<TProps>,
): FunctionComponent<TProps>

const Card = styled(NavLink)

export const Usage = () => <Card to="/foo">Click</Card> // TS2322

// Minimal detector, no generics: this line is silently ACCEPTED here,
// proving NavLink is `any`. In a healthy install it errors with the real
// ForwardRefExoticComponent<NavLinkProps & RefAttributes<HTMLAnchorElement>> type.
export const probe: number = NavLink
