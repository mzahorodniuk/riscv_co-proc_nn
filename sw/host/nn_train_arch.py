#!/usr/bin/env python3
"""Train an autoencoder of another shape for a network RM of the co-processor.

Run with the Python reference's venv:

    ~/maintenance_prediction/.venv/bin/python sw/host/nn_train_arch.py \
        --dims 21-24-12-3-12-24-21 --out sw/host/models/daearch_21-24-12-3-12-24-21.pt

Same data and recipe as the reference's DAEParam model (daeparam_fhi.pt,
scripts/deep_ae_param.py): FHI rides 1-7, windows of 208 samples every 104,
the 21 float features of get_slice_params(), MSE, Adam 1e-3, batch 64,
100 epochs. Only the shape differs (nn_arch.DAEArch), and the seed is fixed.
Prints the float model's healthy/faulty separation on FHI / FHI-BREAK.
"""
import argparse
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
WINDOW, STEP = 208, 104


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dims", required=True, help="layer widths, e.g. 21-24-12-3-12-24-21")
    ap.add_argument("--out", required=True, help="state dict to write (relative to the repository root)")
    ap.add_argument("--epochs", type=int, default=100)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--ref", default=os.path.expanduser("~/maintenance_prediction"))
    args = ap.parse_args()
    out = os.path.join(ROOT, args.out)

    sys.path.insert(0, HERE)
    from nn_arch import DAEArch, parse_dims  # noqa: E402
    dims = parse_dims(args.dims)

    os.chdir(args.ref)
    sys.path.insert(0, args.ref)
    import torch  # noqa: E402
    from torch.utils.data import DataLoader  # noqa: E402
    from lib.utils import (get_indexed_sample_from_data, get_window_slices_from_sample,  # noqa: E402
                           get_slice_params, train, save_model)
    from lib.dataset import ElevatorSliceParams  # noqa: E402

    torch.manual_seed(args.seed)
    np.random.seed(args.seed)

    slices = []
    for n in range(1, 8):
        slices += get_window_slices_from_sample(get_indexed_sample_from_data("data/FHI.npz", n), WINDOW, STEP)
    loader = DataLoader(ElevatorSliceParams(slices), batch_size=64, shuffle=True)

    ae = DAEArch(dims)
    print("dims %s, %d parameters, %d training windows" %
          (dims, sum(p.numel() for p in ae.parameters()), len(slices)))
    losses = train(ae, args.epochs, torch.nn.MSELoss(), torch.optim.Adam(ae.parameters(), lr=0.001), loader)
    print("loss: first %.6f, last %.6f" % (losses[0], losses[-1]))
    save_model(ae, out)

    # Float separation, per ride: mean sum|recon - feat| over the hop-104 windows
    ae.eval()
    means = {}
    for name in ("FHI", "FHI-BREAK"):
        means[name] = []
        for n in range(1, 11):
            ws = get_window_slices_from_sample(get_indexed_sample_from_data("data/%s.npz" % name, n), WINDOW, STEP)
            x = torch.tensor(np.stack([get_slice_params(w) for w in ws]), dtype=torch.float32)
            with torch.no_grad():
                e = (ae(x) - x).abs().sum(1).numpy()
            means[name].append(float(e.mean()))
    h, f = max(means["FHI"]), min(means["FHI-BREAK"])
    print("float score per ride: healthy max %.4f, faulty min %.4f -> %s"
          % (h, f, "SEPARATION HOLDS" if f > h else "NO SEPARATION"))


if __name__ == "__main__":
    main()
