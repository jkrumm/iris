import { meterText } from "../messages";
import type { StatSpec } from "../spec";
import { Time, ToneMark, toneClass, useFormat } from "./format";

function Delta({ delta }: { delta: number }) {
  const tone = delta > 0 ? "good" : delta < 0 ? "bad" : "flat";
  const arrow = delta > 0 ? "▲" : delta < 0 ? "▼" : "▬";
  return (
    <div className={`stat-delta ${tone}`}>
      <span aria-hidden="true">{arrow}</span> {delta > 0 ? "+" : ""}
      {delta}
    </div>
  );
}

function Meter({ fraction, label }: { fraction: number; label: string }) {
  const { locale } = useFormat();
  const clamped = Math.min(1, Math.max(0, fraction));
  const text = meterText(locale, clamped);
  return (
    <div className="stat-meter">
      <div
        className="meter-track"
        role="meter"
        aria-label={label}
        aria-valuemin={0}
        aria-valuemax={1}
        aria-valuenow={clamped}
        aria-valuetext={text}
      >
        <div className="meter-fill" style={{ width: `${clamped * 100}%` }} />
      </div>
      <span className="meter-text">{text}</span>
    </div>
  );
}

export function StatView({ spec }: { spec: StatSpec }) {
  return (
    <div className="stat-grid">
      {spec.items.map((item, index) => (
        <div className={`stat-item ${toneClass(item.tone)}`} key={index}>
          <div className="stat-label">
            {item.tone ? <ToneMark tone={item.tone} /> : null}
            {item.label}
          </div>
          <div className="stat-value">
            {String(item.value)}
            {item.unit ? <span className="stat-unit"> {item.unit}</span> : null}
          </div>
          {item.meter === undefined ? null : <Meter fraction={item.meter} label={item.label} />}
          {item.delta === undefined ? null : <Delta delta={item.delta} />}
          {item.time ? (
            <div className="stat-time">
              <Time instant={item.time} label={item.timeLabel} />
            </div>
          ) : null}
          {item.hint ? <div className="stat-hint">{item.hint}</div> : null}
        </div>
      ))}
    </div>
  );
}
