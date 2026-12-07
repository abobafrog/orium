#!/usr/bin/env python3
"""Render static README figures from the public measurement dataset; no benchmarks."""
import argparse
import json
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt

ROOT = Path(__file__).resolve().parents[1]

def render(preview=False):
    data = json.loads((ROOT / 'docs/benchmarks/2026-12-07.json').read_text())
    plt.rcParams.update({'font.family': 'DejaVu Sans', 'font.size': 11,
                         'svg.fonttype': 'none', 'svg.hashsalt': 'orium-readme-v1',
                         'axes.spines.top': False, 'axes.spines.right': False,
                         'axes.spines.left': False, 'axes.edgecolor': '#bcc9d8',
                         'text.color': '#172b43', 'axes.labelcolor': '#53687e',
                         'xtick.color': '#53687e', 'ytick.color': '#172b43'})
    output = ROOT / 'docs/assets'
    output.mkdir(parents=True, exist_ok=True)
    def chart(name, labels, values, title, subtitle, xlabel, unit, xmax):
        fig, ax = plt.subplots(figsize=(10.8, 3.8), layout='constrained')
        fig.set_facecolor('#f5f8fc'); ax.set_facecolor('#f5f8fc')
        bars = ax.barh(labels, values, color=['#6985ad', '#4b78b8', '#295f9e', '#81a6cf'][:len(values)], height=.52)
        ax.invert_yaxis(); ax.set_xlim(0, xmax); ax.set_xlabel(xlabel, labelpad=12)
        ax.set_axisbelow(True); ax.xaxis.grid(True, color='#dae3ee', linewidth=.7)
        ax.tick_params(axis='y', length=0, pad=12)
        for bar, value in zip(bars, values):
            ax.text(value + xmax*.017, bar.get_y()+bar.get_height()/2,
                    f'{value:.2f} {unit}', va='center', color='#172b43', fontsize=11, weight='bold')
        fig.suptitle(title, x=.02, ha='left', fontsize=19, weight='bold')
        ax.set_title(subtitle, loc='left', fontsize=10, color='#53687e', pad=18)
        fig.savefig(output / (name+'.svg'), metadata={'Date': None, 'Creator': 'ORIUM / Matplotlib'})
        if preview:
            preview_path = ROOT / 'build/open-source-audit' / (name+'.png')
            preview_path.parent.mkdir(parents=True, exist_ok=True)
            fig.savefig(preview_path, dpi=140)
        plt.close(fig)
    regression = next(x for x in data['measurements'] if x['name']=='regression')
    chart('collector-rss', ['Idle', 'Streaming', 'History recording', 'Blocked consumer'],
          [x['peak_rss_kib']/1024 for x in regression['results']],
          'Collector memory · observed peak RSS',
          'macOS Apple Silicon · 4 × 60 s · sampled ps RSS · collector only',
          'MiB = 1,048,576 bytes', 'MiB', 11)
    packages = data['packages']
    chart('packages', [x['label'] for x in packages], [x['bytes']/1_000_000 for x in packages],
          'Separate download packages',
          data['package_scope'], 'MB = 1,000,000 bytes', 'MB', 16)

if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--preview', action='store_true')
    render(parser.parse_args().preview)
