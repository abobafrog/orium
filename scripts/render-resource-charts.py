#!/usr/bin/env python3
"""Render completed resource probes; never starts workloads or invents samples."""
import argparse
import json
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt

ROOT=Path(__file__).resolve().parents[1]


def render(dataset, preview=False):
    data=json.loads(dataset.read_text())
    collector=data['collector'];host=data['host']
    if collector['status']!='passed' or host['status']!='passed':
        raise ValueError('only completed passing probes can become README charts')
    plt.rcParams.update({'font.family':'DejaVu Sans','font.size':10,'svg.fonttype':'none',
                         'svg.hashsalt':'orium-hour-v1','axes.spines.top':False,
                         'axes.spines.right':False,'axes.labelcolor':'#53687e',
                         'text.color':'#172b43','xtick.color':'#53687e','ytick.color':'#53687e'})
    output=ROOT/'docs/assets';output.mkdir(parents=True,exist_ok=True)
    def save(fig,name):
        fig.savefig(output/(name+'.svg'),metadata={'Date':None,'Creator':'ORIUM / Matplotlib'})
        if preview:
            path=ROOT/'build/checks/resource-figures';path.mkdir(parents=True,exist_ok=True)
            fig.savefig(path/(name+'.png'),dpi=140)
        plt.close(fig)
    colors=['#6985ad','#4b78b8','#295f9e','#81a6cf']
    phases=collector['results']
    fig,axes=plt.subplots(1,len(phases),figsize=(12,3.8),sharey=True,layout='constrained')
    fig.set_facecolor('#f5f8fc')
    for ax,phase,color in zip(axes,phases,colors):
        samples=phase['samples'];ax.set_facecolor('#f5f8fc')
        ax.plot([x['elapsed_s']/60 for x in samples],[x['rss_kib']/1024 for x in samples],color=color,lw=2)
        ax.set_title(phase['mode'].capitalize(),fontweight='bold')
        ax.set_xlabel('Minutes · fresh process')
        ax.grid(color='#dae3ee',lw=.6)
        ax.set_ylim(bottom=0)
        ax.text(.03,.94,f"Observed peak {phase['peak_rss_kib']/1024:.2f} MiB",transform=ax.transAxes,va='top',fontsize=9)
    axes[0].set_ylabel('Sampled RSS · MiB')
    fig.suptitle('Collector · four independent 15-minute phases',x=.02,ha='left',fontweight='bold',fontsize=16)
    save(fig,'collector-hour')
    samples=host['samples'];minutes=[s['elapsed_s']/60 for s in samples]
    fig,(rss,cpu)=plt.subplots(2,1,figsize=(11,6),sharex=True,layout='constrained')
    fig.set_facecolor('#f5f8fc')
    for ax in [rss,cpu]:ax.set_facecolor('#f5f8fc');ax.grid(color='#dae3ee',lw=.6)
    rss.plot(minutes,[s['total_rss_kib']/1024 for s in samples],color='#172b43',lw=2,label='Recognized process tree total')
    role_colors={'ui':'#295f9e','transport':'#6985ad','collector':'#70a6a0','host':'#c39762','pairing':'#937caf','git':'#ba8588','screen':'#9b8b73'}
    for role in host['roles_observed']:
        rss.plot(minutes,[s['roles'].get(role,{}).get('rss_kib',0)/1024 for s in samples],color=role_colors[role],lw=1.2,label=role)
    cpu_values=[]
    for sample in samples:
        roles=list(sample['roles'].values())
        complete=all(r.get('interval_cpu_percent') is not None for r in roles)
        cpu_values.append(sum(r['interval_cpu_percent'] for r in roles) if complete else float('nan'))
    cpu.plot(minutes,cpu_values,color='#4b78b8',lw=1.5)
    rss.set_ylabel('Sampled RSS · MiB');rss.set_ylim(bottom=0);rss.legend(fontsize=8,loc='upper left',ncol=3)
    cpu.set_ylabel('Interval CPU · % of one core');cpu.set_xlabel('Elapsed minutes');cpu.set_ylim(bottom=0)
    fig.suptitle('Running Mac Host · passive development-session observation',x=.02,ha='left',fontweight='bold',fontsize=15)
    save(fig,'host-hour')


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('dataset',type=Path)
    p.add_argument('--preview',action='store_true')
    a=p.parse_args();render(a.dataset,a.preview)
