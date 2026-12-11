"""
Generate the post-charge methods comparison for Cell_60 and Cell_12.

The fitted residual is a screening measure, not a validated stripping
classification. This script matches PlotLiStrippingMethods_Cell35.m.

Input: Cell_60.csv and Cell_12.csv from the cyclic-ageing dataset.
Output: LiStrippingMethods_Reviewer2.png and .pdf in the figure-output folder.
Author: GitHub Copilot (for Robinson Medina / Feye Hoekstra)
Date: 2026-08-24
"""

import csv
import sys
from pathlib import Path

import matplotlib
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd

_SCRIPT_DIR = Path(__file__).resolve().parent
for _functions_dir in (_SCRIPT_DIR.parent.parent / 'Functions', _SCRIPT_DIR.parent / 'Functions'):
    if (_functions_dir / 'extractDVdtSegmentsAll.py').is_file():
        sys.path.insert(0, str(_functions_dir))
        break
else:
    raise FileNotFoundError(f'Shared Functions folder not found from {_SCRIPT_DIR}')

from extractDVdtSegmentsAll import extract_dvdt_segments_all  # noqa: E402
from get_figure_output_dir import get_figure_output_dir  # noqa: E402

matplotlib.rcParams['font.family'] = 'serif'
matplotlib.rcParams['font.serif'] = ['Times New Roman']

DATA_ROOT = Path(r'\\tsn.tno.nl\RA-Data\SV\sv-072952\BTS Data\NEXTBMS\ZenodoRoot')
EXAMPLES = (
    ('Cell_60', pd.Timestamp('2024-03-12 18:12:52'), 0),
    ('Cell_12', pd.Timestamp('2024-08-20 13:52:24'), 25),
)
TARGET_CURRENT = -11.6
FIT_WINDOW = (30, 400)
ALPHA_GRID = np.arange(0.10, 2.001, 0.02)
PARAMS = {'tolerance_A': 0.1, 'minSegmentLength': 900,
          'maxSegmentLength': 1500, 'smoothWin': 5}
PUB_FONTSIZE = 8


def _read_interval(csv_path, target):
    """Read an interval using the timestamp origin and subsequent dwell times."""
    with csv_path.open('r', encoding='utf-8-sig', newline='') as stream:
        reader = csv.reader(stream)
        header = next(reader, None)
        first = next(reader, None)
        if not header or header[:3] != ['Time', 'Voltage [V]', 'Current [A]']:
            raise ValueError(f'Unexpected CSV header in {csv_path}')
        if not first or len(first) < 3:
            raise ValueError(f'Missing first data row in {csv_path}')
        origin = pd.to_datetime(first[0], format='%d-%b-%Y %H:%M:%S.%f', errors='raise')
        target_s = (target - origin).total_seconds()
        window_start = target_s - 120
        window_end = target_s + PARAMS['maxSegmentLength'] + 120
        if window_start < 0:
            raise ValueError(f'Requested segment predates available data in {csv_path}')

        elapsed = 0.0
        parts = []
        chunks = pd.read_csv(stream, header=None, usecols=[0, 1, 2], dtype=float,
                             chunksize=250_000, encoding_errors='strict')
        for chunk in chunks:
            rows = chunk.to_numpy()
            delta = rows[:, 0]
            if not np.all(np.isfinite(delta)) or np.any(delta < 0):
                raise ValueError(f'Invalid elapsed time in {csv_path}')
            times = elapsed + np.cumsum(delta)
            elapsed = times[-1]
            keep = (times >= window_start) & (times <= window_end)
            if np.any(keep):
                parts.append(np.column_stack((times[keep], rows[keep, 1:])))
            if elapsed > window_end:
                break
    if elapsed < window_end or not parts:
        raise ValueError(f'The requested interval is incomplete in {csv_path}')
    rows = np.concatenate(parts)
    return origin, rows[:, 0], rows[:, 1], rows[:, 2]


def _extract_trace(csv_path, target):
    """Select the specified segment and fit its smoothed derivative."""
    origin, time_s, voltage, current = _read_interval(csv_path, target)
    time = pd.DatetimeIndex(origin + pd.to_timedelta(time_s, unit='s')).to_numpy()
    gap = np.flatnonzero(np.diff(time_s) > 60) + 1
    time[gap] = np.datetime64('NaT')
    current[gap] = np.nan
    segments = extract_dvdt_segments_all(time, voltage, current, time_s,
                                          TARGET_CURRENT, PARAMS)
    matches = [segment for segment in segments
               if abs((pd.Timestamp(segment['start_time']) - target).total_seconds()) < 2]
    if len(matches) != 1:
        raise ValueError(f'Expected one segment within 2 s of {target} in {csv_path}; '
                         f'found {len(matches)}')
    segment = matches[0]
    t = segment['timeS_interp']
    derivative = segment['dVdt_Vpers']
    mask = (t >= FIT_WINDOW[0]) & (t <= FIT_WINDOW[1]) & np.isfinite(derivative)
    if np.count_nonzero(mask) != FIT_WINDOW[1] - FIT_WINDOW[0] + 1:
        raise ValueError(f'Incomplete fit window in {csv_path}')
    fit_time = t[mask]
    y = derivative[mask]
    best_rss = np.inf
    for alpha in ALPHA_GRID:
        design = np.column_stack((np.ones(len(fit_time)), fit_time ** (-alpha)))
        coefficients, *_ = np.linalg.lstsq(design, y, rcond=None)
        residual = y - design @ coefficients
        rss = float(residual @ residual)
        if rss < best_rss:
            best_rss, best_alpha, best_coefficients = rss, alpha, coefficients
    fit = best_coefficients[0] + best_coefficients[1] * fit_time ** (-best_alpha)
    return {'time': t, 'voltage': segment['voltage_interp'],
            'derivative': derivative * 1000, 'fit_time': fit_time, 'fit': fit * 1000,
            'alpha': best_alpha, 'rmse': np.sqrt(best_rss / len(fit_time)) * 1000,
            'start_time': pd.Timestamp(segment['start_time']), 'count': len(fit_time)}


def main():
    """Generate the MATLAB-equivalent voltage and derivative panels."""
    data_dir = DATA_ROOT / '4_Ageing' / 'Cyclic_ageing_data'
    traces = []
    for cell, target, _ in EXAMPLES:
        csv_path = data_dir / cell / f'{cell}.csv'
        print(f'Reading {cell} around {target}...', flush=True)
        trace = _extract_trace(csv_path, target)
        print(f"{cell}: start {trace['start_time']}, alpha {trace['alpha']:.2f}, "
              f"RMSE {trace['rmse']:.4f} mV/s, N={trace['count']}", flush=True)
        traces.append(trace)

    fig, (ax_v, ax_d) = plt.subplots(2, 1, figsize=(8.33 / 2.54, 6.64 / 2.54))
    colors = [(1, 0, 0), (1 / 255, 17 / 255, 181 / 255)]
    shown_voltage = np.concatenate([tr['voltage'][tr['time'] <= 600] for tr in traces])
    ax_v.axvspan(*FIT_WINDOW, color='0.94', zorder=0)
    for (cell, _, temperature), trace, color in zip(EXAMPLES, traces, colors):
        ax_v.plot(trace['time'], trace['voltage'], color=color, linewidth=1,
                  label=f"{cell.replace('_', ' ')}, {temperature} °C, RMSE {trace['rmse']:.3f} mV/s")
    ax_v.set(xlim=(0, 600), ylim=(shown_voltage.min() - 0.01, shown_voltage.max() + 0.01),
             ylabel='Voltage [V]')
    ax_v.tick_params(labelbottom=False)
    ax_v.legend(loc='lower center', bbox_to_anchor=(0.5, 1), frameon=False,
                fontsize=PUB_FONTSIZE)
    ax_v.text(0.98, 0.94, '(a)', transform=ax_v.transAxes, ha='right', va='top')

    ax_d.axvspan(*FIT_WINDOW, color='0.94', zorder=0)
    for trace, color in zip(traces, colors):
        ax_d.plot(trace['time'], trace['derivative'], color=color, linewidth=1)
        ax_d.plot(trace['fit_time'], trace['fit'], '--', color=color, linewidth=1)
    ax_d.set(xlim=(0, 600), ylim=(-0.95, 0.1),
             xlabel='Time since current step [s]', ylabel='dV/dt [mV/s]')
    ax_d.text(0.02, 0.94, '(b)', transform=ax_d.transAxes, va='top')
    ax_d.text(0.98, 0.06, 'Fit window: 30-400 s; dashed: fit',
              transform=ax_d.transAxes, ha='right', va='bottom')
    for ax in (ax_v, ax_d):
        ax.grid(True)
        ax.tick_params(labelsize=PUB_FONTSIZE)
        for spine in ax.spines.values():
            spine.set_visible(True)
            spine.set_linewidth(0.8)
        for text in (ax.xaxis.label, ax.yaxis.label, *ax.texts):
            text.set_fontsize(PUB_FONTSIZE)
    fig.tight_layout(pad=0.4)
    output_dir = get_figure_output_dir('PlotLiStrippingMethods_Cell35')
    for extension in ('png', 'pdf'):
        output = output_dir / f'LiStrippingMethods_Reviewer2.{extension}'
        fig.savefig(output, dpi=300, bbox_inches='tight')
        print(f'Saved: {output}')
    plt.close(fig)


if __name__ == '__main__':
    main()
