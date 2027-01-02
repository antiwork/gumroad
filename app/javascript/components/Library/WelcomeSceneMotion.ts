// The one clock of the scene, in ms from the moment it appears. Every animation waits for its moment with a delay.
export const AT = {
  box: 80,
  open: 500,
  parts: 620,
  panel: 1450,
  screws: 1420,
  cart: 1700,
  hop: 2360,
  emptied: 3320,
  rustle: 3520,
  cat: 3780,
  idle: 4120,
};
export const STEP = { parts: 90, screws: 25, props: 110 };
// From its start until it touches down.
export const LANDING = { toss: 350, hop: 470 };

const ROLL_IN = `660ms ${AT.cart}ms cubic-bezier(0.2, 0.6, 0.35, 1)`;
const ROLL_OUT = "640ms var(--at) cubic-bezier(0.5, 0, 0.9, 0.6)";

export const sceneStyles = `
/* --u is one unit of the drawings. --ride takes the cart just out of the window, and --roll is that distance divided by
   the radius of its wheels: CSS can only divide two lengths through atan2. */
.welcome-stage { container-type: inline-size; --u: 0.25cqw; --ride: calc(-50vw - 20 * var(--u)); --roll: -970deg; }
@supports (rotate: atan2(1vw + 1cqw, 1cqw)) { .welcome-stage { --roll: calc(-1rad * tan(atan2(50vw + 20 * var(--u), 13 * var(--u)))); } }
.welcome-stage svg { fill: none; stroke: #000; stroke-width: 2.2; stroke-linecap: round; stroke-linejoin: round; overflow: visible; }
.welcome-stage :where(g, path, rect, circle) { transform-box: fill-box; transform-origin: 50% 50%; }

.welcome-box { transform-origin: 82% 97.7%; animation: welcome-drop 560ms ${AT.box}ms both, welcome-recoil ${STEP.parts}ms ${AT.parts + 30}ms 6, welcome-recoil ${STEP.props}ms calc(${AT.emptied + 30}ms - var(--props) * ${STEP.props}ms) var(--props), welcome-rustle 240ms ${AT.rustle}ms; }
@keyframes welcome-drop {
  0% { transform: translateY(-100vh) rotate(-12deg); animation-timing-function: cubic-bezier(0.45, 0, 1, 0.8); }
  50% { transform: translateY(0) rotate(0deg) scale(1); animation-timing-function: ease-out; }
  62% { transform: translateY(0) rotate(0deg) scale(1.1, 0.8); }
  78% { transform: translateY(calc(-9 * var(--u))) rotate(1deg) scale(0.97, 1.05); }
  92% { transform: translateY(0) rotate(0deg) scale(1.03, 0.96); }
}
@keyframes welcome-recoil { 40% { scale: 1.04 0.93; } }
@keyframes welcome-rustle { 15%, 50%, 85% { rotate: -2.5deg; } 32%, 68% { rotate: 2.5deg; } }

.welcome-lid { transform: scaleY(0); transform-origin: 50% 100%; animation: welcome-lid 90ms ${AT.open}ms ease-in both; }
@keyframes welcome-lid { from { transform: scaleY(1); } }
.welcome-side-flap { animation: welcome-side-flap 260ms ${AT.open + 60}ms cubic-bezier(0.3, 1.9, 0.5, 1) both; }
@keyframes welcome-side-flap { from { transform: rotate(var(--spin)) scale(0); } }
.welcome-front-flap { transform-origin: 50% 0; animation: welcome-front-flap 420ms ${AT.open}ms both; }
@keyframes welcome-front-flap {
  0% { opacity: 0; transform: perspective(calc(150 * var(--u))) rotateX(258deg); animation-timing-function: cubic-bezier(0.3, 0, 0.9, 0.8); }
  1% { opacity: 1; }
  60% { transform: perspective(calc(150 * var(--u))) rotateX(0deg); animation-timing-function: ease-out; }
  78% { transform: perspective(calc(150 * var(--u))) rotateX(34deg); animation-timing-function: ease-in; }
  100% { transform: perspective(calc(150 * var(--u))) rotateX(0deg); }
}

.welcome-toss { --lift: -30; animation: welcome-across 480ms var(--at) both, welcome-toss 480ms var(--at) both; }
@keyframes welcome-across {
  0% { translate: calc(var(--x) * var(--u)) 0; animation-timing-function: cubic-bezier(0.7, 0, 0.6, 1); }
  73%, 100% { translate: 0 0; }
}
@keyframes welcome-toss {
  0% { transform: translateY(calc(var(--y) * var(--u))) rotate(var(--spin)) scale(0); animation-timing-function: linear; }
  24% { transform: translateY(calc(var(--y) * 0.16 * var(--u))) rotate(calc(var(--spin) * 0.95)) scale(1); animation-timing-function: cubic-bezier(0.2, 0.6, 0.6, 1); }
  42% { transform: translateY(calc(var(--lift) * var(--u))) rotate(calc(var(--spin) * 0.6)) scale(1); animation-timing-function: cubic-bezier(0.5, 0, 1, 0.7); }
  73% { transform: translateY(calc(2.5 * var(--u))) rotate(0deg) scale(1); }
  86% { transform: translateY(calc(-2.5 * var(--u))) rotate(calc(var(--spin) * 0.01)) scale(1); }
}
.welcome-case .welcome-toss { --lift: -12; }

.welcome-panel { transform-origin: 50% 0; animation: welcome-panel 200ms ${AT.panel}ms cubic-bezier(0.5, 0, 0.9, 0.8) both; }
@keyframes welcome-panel { from { transform: scaleY(0); } }
.welcome-case { transform-origin: 50% 83%; animation: welcome-thump 260ms ${AT.panel}ms; }
@keyframes welcome-thump { 25% { transform: scaleY(0.982); } 60% { transform: scaleY(1.006); } }

.welcome-screw { animation: welcome-across 280ms var(--at) both, welcome-screw 560ms var(--at) both; }
@keyframes welcome-screw {
  0% { transform: translateY(calc(var(--y) * var(--u))) rotate(-900deg) scale(0); animation-timing-function: cubic-bezier(0.2, 0.6, 0.4, 1); }
  40% { transform: translateY(0) rotate(-720deg) scale(2); animation-timing-function: cubic-bezier(0.3, 0, 0.3, 1); }
  100% { transform: translateY(0) rotate(0deg) scale(1); }
}

.welcome-ride { animation: welcome-arrive ${ROLL_IN} both; }
@keyframes welcome-arrive { from { translate: var(--ride) 0; } }
.welcome-load { transform-origin: 0 91%; perspective: calc(520 * var(--u)); animation: welcome-lean 760ms ${AT.cart}ms; }
@keyframes welcome-lean { 45% { transform: skewX(-7deg); } 80% { transform: skewX(3.5deg); } 92% { transform: skewX(-1.5deg); } }
.welcome-cart { translate: var(--ride) 0; animation: welcome-leave ${ROLL_OUT} both; }
@keyframes welcome-leave { from { translate: 0 0; } }
.welcome-wheel { animation: welcome-roll-in ${ROLL_IN}, welcome-roll-out ${ROLL_OUT}; }
@keyframes welcome-roll-in { from { transform: rotate(var(--roll)); } }
@keyframes welcome-roll-out { to { transform: rotate(var(--roll)); } }

.welcome-cover { border: calc(2.2 * var(--u)) solid #000; box-shadow: calc(4 * var(--u)) 0 0 #000; transform-origin: 50% 100%; transform-style: preserve-3d; animation: welcome-hop-across 620ms var(--at) both, welcome-hop 620ms var(--at) both, welcome-turn 620ms var(--at) both; }
.welcome-cover img { backface-visibility: hidden; transform: translateZ(0.5px); }
@keyframes welcome-hop-across {
  0%, 12% { translate: calc(var(--x) * var(--u)) 0; animation-timing-function: cubic-bezier(0.3, 0.3, 0.6, 1); }
  76%, 100% { translate: 0 0; }
}
@keyframes welcome-hop {
  0% { transform: translateY(calc(var(--y) * var(--u))) scale(var(--size)); }
  12% { transform: translateY(calc(var(--y) * var(--u))) scale(calc(var(--size) * 1.05), calc(var(--size) * 0.9)); animation-timing-function: cubic-bezier(0.2, 0.7, 0.5, 1); }
  50% { transform: translateY(calc(-30 * var(--u))) scale(1.04, 1.04); animation-timing-function: cubic-bezier(0.6, 0.1, 1, 0.8); }
  76% { transform: translateY(calc(2.5 * var(--u))) scale(1, 1); }
  84% { transform: translateY(calc(2.5 * var(--u))) scale(1.03, 0.96); }
  94% { transform: translateY(calc(-1 * var(--u))) scale(0.99, 1.01); }
}
@keyframes welcome-turn {
  0%, 12% { rotate: y 0deg; animation-timing-function: cubic-bezier(0.3, 0.3, 0.6, 1); }
  76% { rotate: y 356deg; }
  86% { rotate: y 371deg; }
  100% { rotate: y 360deg; }
}
@keyframes welcome-dip { 30% { transform: translateY(2.5px); } 70% { transform: translateY(-1px); } }

.welcome-puff { opacity: 0; animation: welcome-puff 320ms var(--at) ease-out; }
@keyframes welcome-puff {
  0% { opacity: 1; transform: scale(0.86, 0.6); }
  60% { opacity: 1; }
  100% { opacity: 0; transform: scale(1.06, 1.15); }
}

.welcome-tip { transform: rotate(-11deg); transform-origin: 0 100%; animation: welcome-tip 300ms calc(var(--at) + ${LANDING.toss + 50}ms) both; }
@keyframes welcome-tip {
  0% { transform: translateX(-14px) rotate(0deg); animation-timing-function: cubic-bezier(0.6, 0, 1, 0.7); }
  60% { transform: translateX(0) rotate(-11deg); animation-timing-function: ease-out; }
  78% { transform: translateX(0) rotate(-8deg); animation-timing-function: ease-in; }
}
.welcome-leaves { transform-origin: 50% 100%; animation: welcome-shake 420ms calc(var(--at) + ${LANDING.toss}ms), welcome-sway 3200ms ${AT.idle}ms ease-in-out infinite; }
@keyframes welcome-shake { 20% { transform: scaleY(0.86); } 45% { transform: rotate(-7deg); } 70% { transform: rotate(4deg); } }
@keyframes welcome-sway { 25% { transform: rotate(3deg); } 75% { transform: rotate(-3deg); } }
.welcome-record { animation: welcome-record-across 620ms var(--at) both, welcome-record 620ms var(--at) both; }
@keyframes welcome-record-across {
  0% { translate: calc(var(--x) * var(--u)) 0; animation-timing-function: linear; }
  45% { translate: calc(var(--x) * 0.5 * var(--u)) 0; animation-timing-function: cubic-bezier(0.3, 0.6, 0.6, 1); }
  86% { translate: calc(-4 * var(--u)) 0; animation-timing-function: ease-in-out; }
}
@keyframes welcome-record {
  0% { transform: translateY(calc(var(--y) * var(--u))) rotate(var(--spin)) scale(0); animation-timing-function: cubic-bezier(0.25, 0.7, 0.5, 1); }
  26% { transform: translateY(calc(-12 * var(--u))) rotate(calc(var(--spin) * 0.72)) scale(1); animation-timing-function: cubic-bezier(0.6, 0, 1, 0.7); }
  45% { transform: translateY(0) rotate(calc(var(--spin) * 0.5)) scale(1); animation-timing-function: cubic-bezier(0.3, 0.6, 0.6, 1); }
  86% { transform: translateY(0) rotate(-6deg) scale(1); animation-timing-function: ease-in-out; }
}

.welcome-paw { transform-origin: 50% 0; animation: welcome-paw 200ms var(--at) both; }
@keyframes welcome-paw { 0% { transform: scaleY(0); } 55% { transform: scaleY(1.3); } }
.welcome-cat { transform-origin: 50% 100%; animation: welcome-cat 420ms ${AT.cat}ms both; }
@keyframes welcome-cat {
  0% { opacity: 0; transform: translateY(calc(56 * var(--u))) scale(0.8); animation-timing-function: cubic-bezier(0.2, 0.6, 0.4, 1); }
  1% { opacity: 1; }
  45% { transform: translateY(calc(-7 * var(--u))) scale(0.95, 1.06); }
  72% { transform: translateY(calc(2 * var(--u))) scale(1.04, 0.95); }
}
.welcome-eyes { animation: welcome-blink 4000ms ${AT.idle}ms infinite; }
@keyframes welcome-blink { 0%, 3%, 58%, 62%, 100% { transform: scaleY(1); } 1.5%, 60% { transform: scaleY(0); } }
.welcome-pupils { animation: welcome-look 4000ms ${AT.idle}ms infinite; }
@keyframes welcome-look { 0%, 1.4%, 60%, 100% { transform: translate(0, 0); } 1.5%, 59.9% { transform: translate(2px, 2px); } }

@media (prefers-reduced-motion: reduce) { .welcome-stage * { animation: none !important; } }
`;
