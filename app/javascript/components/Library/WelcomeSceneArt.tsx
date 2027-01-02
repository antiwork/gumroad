import * as React from "react";

export const STAGE = { width: 400, height: 530 };

export type Rect = [x: number, y: number, width: number, height: number];

export const place = ([x, y, width, height]: Rect): React.CSSProperties => ({
  position: "absolute",
  left: `${(x / STAGE.width) * 100}%`,
  top: `${(y / STAGE.height) * 100}%`,
  width: `${(width / STAGE.width) * 100}%`,
  height: `${(height / STAGE.height) * 100}%`,
});

export const Piece = ({ rect, style, children, ...props }: { rect: Rect } & React.ComponentProps<"div">) => (
  // The box moves, not the drawing: Chrome cannot run `translate` on an SVG element off the main thread.
  <div {...props} style={{ ...place(rect), ...style }}>
    <svg viewBox={`0 0 ${rect[2]} ${rect[3]}`} className="block size-full">
      {children}
    </svg>
  </div>
);

export const BoxFront = () => (
  <>
    <path
      d="M28 64L37 52L16 38L5 49Z"
      className="welcome-side-flap fill-orange"
      style={{ "--spin": "60deg", transformOrigin: "100% 100%" }}
    />
    <path
      d="M120 64L111 52L132 38L143 49Z"
      className="welcome-side-flap fill-orange"
      style={{ "--spin": "-60deg", transformOrigin: "0% 100%" }}
    />
    <path d="M28 64L37 52H111L120 64Z" className="welcome-lid fill-orange" />
    <rect x={28} y={64} width={92} height={66} className="fill-orange" />
    <path d="M68 64H80V80H68Z" fill="#000" />
    <path d="M62 94H86V120H62ZM62 103H86M62 111H86" />
  </>
);

export const Screw = ({ turned }: { turned: number }) => (
  <g transform={`rotate(${turned})`}>
    <circle cx={5} cy={5} r={4} className="fill-orange" strokeWidth={1.8} />
    <path d="M2 5H8" strokeWidth={1.8} />
  </g>
);

export const Cart = () => (
  <>
    <path d="M10 84L2 6" strokeWidth={9} />
    <path d="M10 84L2 6" strokeWidth={4.6} stroke="#fff" />
    <path d="M2 4H-10" strokeWidth={9} />
    <rect x={4} y={84} width={172} height={12} rx={3} className="fill-red" />
    {[36, 144].map((x) => (
      <g key={x} className="welcome-wheel">
        <circle cx={x} cy={107} r={13} className="fill-white" />
        <path d={`M${x - 9} 107H${x + 9}M${x} 98V116`} />
        <circle cx={x} cy={107} r={3} fill="#000" />
      </g>
    ))}
  </>
);

export const Books = () => (
  <>
    <rect y={6} width={15} height={78} className="fill-yellow" />
    <path d="M0 16H15M0 22H15" />
    <rect x={15} y={16} width={12} height={68} className="fill-green" />
    <rect x={27} width={19} height={84} className="fill-white" />
    <rect x={31} y={10} width={11} height={22} className="fill-pink" />
    <g className="welcome-tip">
      <rect x={61} y={14} width={14} height={70} className="fill-purple" />
      <path d="M61 25H75M61 72H75" />
    </g>
  </>
);

export const Plant = () => (
  <>
    <g className="welcome-leaves fill-green">
      <path d="M28 62V32" />
      <path d="M28 55C14 56 4 46 2 27C18 28 28 38 28 55Z" />
      <path d="M28 52C27 33 38 22 55 22C56 40 46 52 28 52Z" />
      <path d="M28 36C17 26 16 12 25 1C36 10 37 25 28 36Z" />
    </g>
    <path d="M10 59H46L43 90H14Z" className="fill-red" />
    <path d="M11 69H45" />
  </>
);

export const Vinyl = () => (
  <>
    <circle cx={38} cy={38} r={37} fill="#000" />
    <path d="M15 31A24 24 0 0 1 32 14M61 45A24 24 0 0 1 44 62" stroke="#fff" strokeWidth={1.6} />
    <circle cx={38} cy={38} r={12} className="fill-pink" />
    <circle cx={38} cy={38} r={2.5} fill="#000" />
  </>
);

export const BookStack = () => (
  <>
    <rect y={28} width={80} height={14} className="fill-orange" />
    <path d="M12 28V42M66 28V42" />
    <rect x={6} y={14} width={68} height={14} className="fill-purple" />
    <rect x={2} y={3} width={64} height={11} className="fill-white" />
    <path d="M54 3V14" />
  </>
);

export const Cat = () => (
  <>
    <path d="M7 2L21 13Q30 10 39 13L53 2Q61 20 56 37Q53 47 46 51L50 76H10L14 51Q7 47 4 37Q-1 20 7 2Z" fill="#000" />
    <path d="M10 9L17 15L9 20ZM50 9L43 15L51 20Z" className="fill-pink" stroke="none" />
    <path d="M12 31Q19 36 26 31M34 31Q41 36 48 31" stroke="#fff" />
    <g className="welcome-eyes">
      <circle cx={19} cy={30} r={8.5} fill="#fff" />
      <circle cx={41} cy={30} r={8.5} fill="#fff" />
      <g className="welcome-pupils" fill="#000">
        <circle cx={17} cy={28} r={4.8} />
        <circle cx={39} cy={28} r={4.8} />
        <path d="M15.5 26H15.6M37.5 26H37.6" stroke="#fff" strokeWidth={3.4} />
      </g>
    </g>
    <path d="M27 40H33L30 43.5Z" className="fill-pink" stroke="none" />
  </>
);

export const Paw = () => (
  <>
    <path d="M0 0H15V8A7.5 7 0 0 1 0 8Z" fill="#000" />
    <path d="M5 10V14M10 10V14" stroke="#fff" strokeWidth={1.4} />
  </>
);

export const Puff = ({ rect, at, className }: { rect: Rect; at: string; className?: string }) => {
  const right = rect[2] - 14;
  return (
    <Piece rect={rect} className="welcome-puff" style={{ "--at": at }}>
      <path
        d={`M14 24H3M15 17L6 11M21 13L17 4M${right} 24h11M${right - 1} 17l9 -6M${right - 7} 13l4 -9`}
        className={className}
      />
    </Piece>
  );
};
