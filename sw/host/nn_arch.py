"""Fully connected autoencoder of any shape, for the NN co-processor's RMs.

DAEArch(dims) is a chain of Linear layers dims[0] -> dims[1] -> ... -> dims[-1],
split at the narrowest layer (the latent) into an encoder and a decoder.
Every layer is followed by a ReLU except the latent layer and the last one.
For dims = [21, 32, 2, 32, 21] this is exactly the reference's DAEParam(21)
(same modules, same state-dict keys), so its .pt files load unchanged.
"""
import torch.nn as nn


def parse_dims(text):
    """'21-24-12-3-12-24-21' -> [21, 24, 12, 3, 12, 24, 21]"""
    dims = [int(v) for v in text.replace(",", "-").split("-") if v]
    if len(dims) < 3:
        raise ValueError("an autoencoder needs at least one hidden layer: %s" % text)
    return dims


def latent_layer(dims):
    """Index of the layer whose output is the latent (the narrowest one)."""
    inner = dims[1:-1]
    return inner.index(min(inner))


def relu_after(dims):
    k = latent_layer(dims)
    n = len(dims) - 1
    return tuple(i != k and i != n - 1 for i in range(n))


class DAEArch(nn.Module):
    def __init__(self, dims):
        super().__init__()
        self.dims = list(dims)
        k = latent_layer(self.dims)
        relu = relu_after(self.dims)

        def chain(lo, hi):
            mods = []
            for i in range(lo, hi):
                mods.append(nn.Linear(self.dims[i], self.dims[i + 1]))
                if relu[i]:
                    mods.append(nn.ReLU())
            return nn.Sequential(*mods)

        self.encoder = chain(0, k + 1)
        self.decoder = chain(k + 1, len(self.dims) - 1)

    def forward(self, x):
        return self.decoder(self.encoder(x))

    def linears(self):
        return [m for m in list(self.encoder) + list(self.decoder) if isinstance(m, nn.Linear)]
