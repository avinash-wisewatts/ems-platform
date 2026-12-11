import { describe, expect, it } from "vitest";
import { render, screen } from "@testing-library/react";
import { ChartFrame, formatValue } from "./ChartFrame";

const points = [
  { t: Date.parse("2026-06-01T00:00:00Z"), value: 21.1 },
  { t: Date.parse("2026-06-01T01:00:00Z"), value: 21.4 },
  { t: Date.parse("2026-06-01T02:00:00Z"), value: null }, // a gap, not a zero
  { t: Date.parse("2026-06-01T03:00:00Z"), value: 22.0 },
];

describe("ChartFrame -- the single charting foundation", () => {
  it("renders an accessible SVG chart for a time series", () => {
    const { container } = render(
      <ChartFrame points={points} valueLabel="Temperature" unit="degC" width={600} height={240} />,
    );
    const frame = screen.getByTestId("chart-frame");
    expect(frame).toHaveAttribute("aria-label", expect.stringContaining("Temperature"));
    expect(container.querySelector("svg")).toBeInTheDocument();
    // Recharts renders one <path> for the line series.
    expect(container.querySelector("path.recharts-line-curve")).toBeInTheDocument();
  });

  it("renders with an empty series without throwing", () => {
    const { container } = render(
      <ChartFrame points={[]} valueLabel="Humidity" width={400} height={200} />,
    );
    expect(container.querySelector("svg")).toBeInTheDocument();
  });

  it("renders without a timeZone or axisUnitLabel exactly as before (opt-in, not a behavior change for existing callers)", () => {
    const { container } = render(
      <ChartFrame points={points} valueLabel="Temperature" unit="degC" width={600} height={240} />,
    );
    expect(container.querySelector(".recharts-label")).toBeNull();
  });

  it("shows a Y-axis unit label only when axisUnitLabel is true and a unit is given", () => {
    const { container } = render(
      <ChartFrame points={points} valueLabel="Demand" unit="kW" axisUnitLabel width={600} height={240} />,
    );
    expect(container.querySelector(".recharts-label")).toHaveTextContent("kW");
  });

  it("accepts a timeZone prop without throwing (axis/tooltip formatting is timezone-aware)", () => {
    const { container } = render(
      <ChartFrame points={points} valueLabel="Demand" unit="kW" timeZone="Asia/Kolkata" width={600} height={240} />,
    );
    expect(container.querySelector("svg")).toBeInTheDocument();
  });
});

describe("ChartFrame bar variant -- every bar stays inside the plot area", () => {
  const HOUR = 3_600_000;
  const START = Date.parse("2026-06-01T00:30:00Z");
  const series = (n: number, step = HOUR) =>
    Array.from({ length: n }, (_, i) => ({ t: START + i * step, value: 10 + (i % 5) }));

  /** Bar extents and the plot's own left/right edges, read from the SVG. */
  function geometry(chartPoints: { t: number; value: number | null }[], width: number) {
    const { container } = render(
      <ChartFrame points={chartPoints} valueLabel="Energy Usage" unit="kWh" variant="bar" width={width} height={260} />,
    );
    const num = (el: Element, name: string) => Number(el.getAttribute(name));
    const axis = container.querySelector(".recharts-xAxis .recharts-cartesian-axis-line")!;
    const bars = [...container.querySelectorAll(".recharts-bar-rectangle path")].map((el) => ({
      left: num(el, "x"),
      right: num(el, "x") + num(el, "width"),
      width: num(el, "width"),
    }));
    return { plotLeft: num(axis, "x1"), plotRight: num(axis, "x2"), bars };
  }

  it.each([
    ["2 bars, desktop", 2, 1100],
    ["24 hourly bars, desktop", 24, 1100],
    ["24 hourly bars, tablet", 24, 640],
    ["24 hourly bars, phone", 24, 300],
    ["31 days of hourly bars, phone", 744, 300],
  ])("%s: first and last bars are clear of the edges and evenly spaced", (_name, count, width) => {
    const { plotLeft, plotRight, bars } = geometry(series(count), width);
    expect(bars).toHaveLength(count);
    const first = bars[0]!;
    const last = bars[count - 1]!;
    expect(first.width).toBeGreaterThan(0);
    expect(first.left).toBeGreaterThanOrEqual(plotLeft);
    expect(last.right).toBeLessThanOrEqual(plotRight);
    // Same clearance at both ends, one constant pitch in between (1 px: Recharts rounds bar widths).
    expect(Math.abs(first.left - plotLeft - (plotRight - last.right))).toBeLessThanOrEqual(1);
    const pitch = (plotRight - plotLeft) / count;
    for (let i = 1; i < count; i++) expect(bars[i]!.left - bars[i - 1]!.left).toBeCloseTo(pitch, 3);
  });

  it("keeps unequal calendar periods (months) inside the plot area", () => {
    const months = [0, 1, 2, 3, 4].map((m) => ({ t: Date.UTC(2026, m, 1), value: 100 }));
    const { plotLeft, plotRight, bars } = geometry(months, 640);
    expect(bars[0]!.left).toBeGreaterThanOrEqual(plotLeft);
    expect(bars[4]!.right).toBeLessThanOrEqual(plotRight);
  });

  it("renders a single bar inside the plot area", () => {
    const { plotLeft, plotRight, bars } = geometry(series(1), 640);
    expect(bars).toHaveLength(1);
    expect(bars[0]!.width).toBeGreaterThan(0);
    expect(bars[0]!.left).toBeGreaterThanOrEqual(plotLeft);
    expect(bars[0]!.right).toBeLessThanOrEqual(plotRight);
  });
});

describe("formatValue -- universal 2-decimal rounding for Y-axis ticks and the hover tooltip", () => {
  it("rounds a number to exactly 2 decimal places", () => {
    expect(formatValue(21.123456)).toBe("21.12");
    expect(formatValue(68.7)).toBe("68.70");
    expect(formatValue(0)).toBe("0.00");
  });

  it("rounds (not truncates) the third decimal", () => {
    expect(formatValue(21.999)).toBe("22.00");
  });

  it("passes non-numeric values through unchanged", () => {
    expect(formatValue("n/a")).toBe("n/a");
  });
});
