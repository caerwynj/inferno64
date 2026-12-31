implement Autograd;

#
# autograd — Reverse-mode automatic differentiation & AdamW optimizer over NDArray.
# Supports MatMul, Add/Sub/Mul, AddBias, Transpose, ReLU, GELU, Tanh,
# LayerNorm, Causal Self-Attention, Embedding lookup, Softmax Cross-Entropy, MSE,
# AdamW, and numerical finite-difference gradient verification.
#

include "sys.m";
	sys: Sys;
	print: import sys;
include "math.m";
	math: Math;
include "ndarray.m";
	np: Ndarray;
	ndarray: import np;
include "autograd.m";

next_id := 1;

init()
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	np = load Ndarray Ndarray->PATH;
	np->init();
}

mk_zero_like(d: ndarray): ndarray
{
	return ndarray(d.m, d.n, d.n, array[d.m * d.n] of { * => 0.0 });
}

tensor(d: ndarray, req_grad: int): ref Tensor
{
	id := next_id++;
	nd := ndarray(d.m, d.n, d.n, d.a);
	return ref Tensor(id, nd, mk_zero_like(nd), OP_LEAF, nil, 0.0, nil, nil, nil, req_grad, 0);
}

param(m, n: int, std: real): ref Tensor
{
	r := np->randn(m, n);
	# Center uniform [0,1) around 0 -> [-0.5, 0.5) * 2*std
	a := r.a;
	for(i := 0; i < len a; i++)
		a[i] = (a[i] - 0.5) * 2.0 * std;
	return tensor(ndarray(m, n, n, a), 1);
}

zeros_param(m, n: int): ref Tensor
{
	return tensor(ndarray(m, n, n, array[m * n] of { * => 0.0 }), 1);
}

ones_param(m, n: int): ref Tensor
{
	return tensor(ndarray(m, n, n, array[m * n] of { * => 1.0 }), 1);
}

accum(dst: ref Tensor, g: array of real)
{
	if(dst == nil || !dst.requires_grad)
		return;
	a := dst.grad.a;
	for(i := 0; i < len a; i++)
		a[i] += g[i];
}

Tensor.zero_grad(t: self ref Tensor)
{
	a := t.grad.a;
	for(i := 0; i < len a; i++)
		a[i] = 0.0;
}

# --- Forward Operations -------------------------------------------------

add(a, b: ref Tensor): ref Tensor
{
	aa := a.data.a;
	ba := b.data.a;
	out := array[len aa] of real;
	for(i := 0; i < len aa; i++)
		out[i] = aa[i] + ba[i];
	nd := ndarray(a.data.m, a.data.n, a.data.n, out);
	rg := a.requires_grad || b.requires_grad;
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_ADD, a :: b :: nil, 0.0, nil, nil, nil, rg, 0);
}

sub(a, b: ref Tensor): ref Tensor
{
	aa := a.data.a;
	ba := b.data.a;
	out := array[len aa] of real;
	for(i := 0; i < len aa; i++)
		out[i] = aa[i] - ba[i];
	nd := ndarray(a.data.m, a.data.n, a.data.n, out);
	rg := a.requires_grad || b.requires_grad;
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_SUB, a :: b :: nil, 0.0, nil, nil, nil, rg, 0);
}

mul(a, b: ref Tensor): ref Tensor
{
	aa := a.data.a;
	ba := b.data.a;
	out := array[len aa] of real;
	for(i := 0; i < len aa; i++)
		out[i] = aa[i] * ba[i];
	nd := ndarray(a.data.m, a.data.n, a.data.n, out);
	rg := a.requires_grad || b.requires_grad;
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_MUL, a :: b :: nil, 0.0, nil, nil, nil, rg, 0);
}

# Row-major C[M, N] = A[M, K] @ B[K, N] via C-speed math->gemm:
# Column-major C^T[N, M] = B^T[N, K] @ A^T[K, M]
matmul(a, b: ref Tensor): ref Tensor
{
	M := a.data.m;
	K := a.data.n;
	N := b.data.n;
	c := array[M * N] of { * => 0.0 };
	math->gemm('N', 'N', N, M, K, 1.0, b.data.a, N, a.data.a, K, 0.0, c, N);
	nd := ndarray(M, N, N, c);
	rg := a.requires_grad || b.requires_grad;
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_MATMUL, a :: b :: nil, 0.0, nil, nil, nil, rg, 0);
}

scale(a: ref Tensor, s: real): ref Tensor
{
	aa := a.data.a;
	out := array[len aa] of real;
	for(i := 0; i < len aa; i++)
		out[i] = aa[i] * s;
	nd := ndarray(a.data.m, a.data.n, a.data.n, out);
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_SCALE, a :: nil, s, nil, nil, nil, a.requires_grad, 0);
}

# x: [M, N], b: [1, N] -> [M, N]
add_bias(x, b: ref Tensor): ref Tensor
{
	M := x.data.m;
	N := x.data.n;
	out := array[M * N] of real;
	xa := x.data.a;
	ba := b.data.a;
	for(i := 0; i < M; i++) {
		base := i * N;
		for(j := 0; j < N; j++)
			out[base + j] = xa[base + j] + ba[j];
	}
	nd := ndarray(M, N, N, out);
	rg := x.requires_grad || b.requires_grad;
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_ADDBIAS, x :: b :: nil, 0.0, nil, nil, nil, rg, 0);
}

rm_transpose(d: ndarray): ndarray
{
	M := d.m;
	N := d.n;
	src := d.a;
	dst := array[M * N] of real;
	for(i := 0; i < M; i++)
		for(j := 0; j < N; j++)
			dst[j * M + i] = src[i * N + j];
	return ndarray(N, M, M, dst);
}

transpose(a: ref Tensor): ref Tensor
{
	out := rm_transpose(a.data);
	return ref Tensor(next_id++, out, mk_zero_like(out), OP_TRANSPOSE, a :: nil, 0.0, nil, nil, nil, a.requires_grad, 0);
}

relu(a: ref Tensor): ref Tensor
{
	xa := a.data.a;
	out := array[len xa] of real;
	for(i := 0; i < len xa; i++) {
		if(xa[i] > 0.0) out[i] = xa[i];
		else out[i] = 0.0;
	}
	nd := ndarray(a.data.m, a.data.n, a.data.n, out);
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_RELU, a :: nil, 0.0, nil, nil, nil, a.requires_grad, 0);
}

# Exact tanh-approximation GELU: 0.5*x*(1 + tanh(sqrt(2/pi)*(x + 0.044715*x^3)))
SQRT_2_PI: con 0.7978845608028654;

gelu(a: ref Tensor): ref Tensor
{
	xa := a.data.a;
	out := array[len xa] of real;
	for(i := 0; i < len xa; i++) {
		x := xa[i];
		u := SQRT_2_PI * (x + 0.044715 * x * x * x);
		out[i] = 0.5 * x * (1.0 + math->tanh(u));
	}
	nd := ndarray(a.data.m, a.data.n, a.data.n, out);
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_GELU, a :: nil, 0.0, nil, nil, nil, a.requires_grad, 0);
}

tanh_op(a: ref Tensor): ref Tensor
{
	xa := a.data.a;
	out := array[len xa] of real;
	for(i := 0; i < len xa; i++)
		out[i] = math->tanh(xa[i]);
	nd := ndarray(a.data.m, a.data.n, a.data.n, out);
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_TANH, a :: nil, 0.0, nil, nil, nil, a.requires_grad, 0);
}

# LayerNorm over each row of x [M, N], with gamma [1, N] and beta [1, N].
layernorm(x, gamma, beta: ref Tensor, eps: real): ref Tensor
{
	M := x.data.m;
	N := x.data.n;
	xa := x.data.a;
	ga := gamma.data.a;
	ba := beta.data.a;
	out := array[M * N] of real;
	xhat := array[M * N] of real;
	invstd := array[M] of real;

	for(i := 0; i < M; i++) {
		base := i * N;
		mu := 0.0;
		for(j := 0; j < N; j++)
			mu += xa[base + j];
		mu /= real N;
		var := 0.0;
		for(j = 0; j < N; j++) {
			d := xa[base + j] - mu;
			var += d * d;
		}
		var /= real N;
		is := 1.0 / math->sqrt(var + eps);
		invstd[i] = is;
		for(j = 0; j < N; j++) {
			xh := (xa[base + j] - mu) * is;
			xhat[base + j] = xh;
			out[base + j] = xh * ga[j] + ba[j];
		}
	}
	nd := ndarray(M, N, N, out);
	rg := x.requires_grad || gamma.requires_grad || beta.requires_grad;
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_LAYERNORM,
		x :: gamma :: beta :: nil, eps, nil, xhat, invstd, rg, 0);
}

# Fused Softmax + Cross-Entropy loss over logits [T, V] and targets [T].
# Returns scalar [1, 1] mean loss.
softmax_ce(logits: ref Tensor, targets: array of int): ref Tensor
{
	T := logits.data.m;
	V := logits.data.n;
	la := logits.data.a;
	probs := array[T * V] of real;
	loss := 0.0;
	for(i := 0; i < T; i++) {
		base := i * V;
		mx := la[base];
		for(j := 1; j < V; j++)
			if(la[base + j] > mx)
				mx = la[base + j];
		s := 0.0;
		for(j = 0; j < V; j++) {
			e := math->exp(la[base + j] - mx);
			probs[base + j] = e;
			s += e;
		}
		inv := 1.0 / s;
		for(j = 0; j < V; j++)
			probs[base + j] *= inv;
		tgt := targets[i];
		p := probs[base + tgt];
		if(p < 1e-12)
			p = 1e-12;
		loss -= math->log(p);
	}
	loss /= real T;
	nd := ndarray(1, 1, 1, array[] of { loss });
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_SOFTMAX_CE,
		logits :: nil, 0.0, targets, probs, nil, logits.requires_grad, 0);
}

mse_loss(pred, target: ref Tensor): ref Tensor
{
	pa := pred.data.a;
	ta := target.data.a;
	n := len pa;
	s := 0.0;
	for(i := 0; i < n; i++) {
		d := pa[i] - ta[i];
		s += d * d;
	}
	nd := ndarray(1, 1, 1, array[] of { s / real n });
	rg := pred.requires_grad || target.requires_grad;
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_MSE, pred :: target :: nil, 0.0, nil, nil, nil, rg, 0);
}

# Row embedding lookup: table [V, D], indices [T] -> [T, D]
embed(table: ref Tensor, indices: array of int): ref Tensor
{
	T := len indices;
	D := table.data.n;
	ta := table.data.a;
	out := array[T * D] of real;
	for(i := 0; i < T; i++) {
		r := indices[i];
		sbase := r * D;
		dbase := i * D;
		for(j := 0; j < D; j++)
			out[dbase + j] = ta[sbase + j];
	}
	nd := ndarray(T, D, D, out);
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_EMBED,
		table :: nil, 0.0, indices, nil, nil, table.requires_grad, 0);
}

# Scaled causal dot-product self-attention: Q, K, V are [T, D] -> [T, D]
causal_attn(q, k, v: ref Tensor): ref Tensor
{
	T := q.data.m;
	D := q.data.n;
	qa := q.data.a;
	ka := k.data.a;
	va := v.data.a;
	sc := 1.0 / math->sqrt(real D);

	# A[i, j] = softmax(Q[i] . K[j] * sc) for j <= i, else 0
	A := array[T * T] of { * => 0.0 };
	for(i := 0; i < T; i++) {
		mx := -1e30;
		for(j := 0; j <= i; j++) {
			dot := 0.0;
			qi := i * D;
			kj := j * D;
			for(d := 0; d < D; d++)
				dot += qa[qi + d] * ka[kj + d];
			val := dot * sc;
			A[i * T + j] = val;
			if(val > mx) mx = val;
		}
		s := 0.0;
		for(j = 0; j <= i; j++) {
			e := math->exp(A[i * T + j] - mx);
			A[i * T + j] = e;
			s += e;
		}
		inv := 1.0 / s;
		for(j = 0; j <= i; j++)
			A[i * T + j] *= inv;
	}

	# Out = A @ V
	out := array[T * D] of { * => 0.0 };
	for(i = 0; i < T; i++) {
		for(j := 0; j <= i; j++) {
			w := A[i * T + j];
			vj := j * D;
			oi := i * D;
			for(d := 0; d < D; d++)
				out[oi + d] += w * va[vj + d];
		}
	}
	nd := ndarray(T, D, D, out);
	rg := q.requires_grad || k.requires_grad || v.requires_grad;
	return ref Tensor(next_id++, nd, mk_zero_like(nd), OP_CAUSAL_ATTN,
		q :: k :: v :: nil, sc, nil, A, nil, rg, 0);
}

# --- Reverse-Mode Backward Pass -----------------------------------------

build_topo(t: ref Tensor, topo: list of ref Tensor): list of ref Tensor
{
	if(t == nil || t.visited)
		return topo;
	t.visited = 1;
	for(pl := t.parents; pl != nil; pl = tl pl)
		topo = build_topo(hd pl, topo);
	return t :: topo;
}

backward_node(t: ref Tensor)
{
	g := t.grad.a;
	case t.op {
	OP_LEAF =>
		;
	OP_ADD =>
		a := hd t.parents;
		b := hd tl t.parents;
		accum(a, g);
		accum(b, g);
	OP_SUB =>
		a := hd t.parents;
		b := hd tl t.parents;
		accum(a, g);
		if(b.requires_grad) {
			ba := b.grad.a;
			for(i := 0; i < len g; i++)
				ba[i] -= g[i];
		}
	OP_MUL =>
		a := hd t.parents;
		b := hd tl t.parents;
		if(a.requires_grad) {
			aa := a.grad.a;
			bd := b.data.a;
			for(i := 0; i < len g; i++)
				aa[i] += g[i] * bd[i];
		}
		if(b.requires_grad) {
			ba := b.grad.a;
			ad := a.data.a;
			for(i := 0; i < len g; i++)
				ba[i] += g[i] * ad[i];
		}
	OP_MATMUL =>
		a := hd t.parents;
		b := hd tl t.parents;
		M := a.data.m;
		K := a.data.n;
		N := b.data.n;
		if(a.requires_grad) {
			# dA[M, K] += dC[M, N] @ B^T[N, K]  =>  col-maj dA^T[K, M] += B[K, N] @ dC^T[N, M]
			math->gemm('T', 'N', K, M, N, 1.0, b.data.a, N, t.grad.a, N, 1.0, a.grad.a, K);
		}
		if(b.requires_grad) {
			# dB[K, N] += A^T[K, M] @ dC[M, N]  =>  col-maj dB^T[N, K] += dC^T[N, M] @ A[M, K]
			math->gemm('N', 'T', N, K, M, 1.0, t.grad.a, N, a.data.a, K, 1.0, b.grad.a, N);
		}
	OP_SCALE =>
		a := hd t.parents;
		if(a.requires_grad) {
			aa := a.grad.a;
			s := t.scalar;
			for(i := 0; i < len g; i++)
				aa[i] += g[i] * s;
		}
	OP_ADDBIAS =>
		x := hd t.parents;
		b := hd tl t.parents;
		accum(x, g);
		if(b.requires_grad) {
			M := t.data.m;
			N := t.data.n;
			ba := b.grad.a;
			for(i := 0; i < M; i++) {
				base := i * N;
				for(j := 0; j < N; j++)
					ba[j] += g[base + j];
			}
		}
	OP_TRANSPOSE =>
		a := hd t.parents;
		if(a.requires_grad) {
			dt := rm_transpose(t.grad);
			accum(a, dt.a);
		}
	OP_RELU =>
		a := hd t.parents;
		if(a.requires_grad) {
			aa := a.grad.a;
			ad := a.data.a;
			for(i := 0; i < len g; i++)
				if(ad[i] > 0.0)
					aa[i] += g[i];
		}
	OP_GELU =>
		a := hd t.parents;
		if(a.requires_grad) {
			aa := a.grad.a;
			ad := a.data.a;
			for(i := 0; i < len g; i++) {
				x := ad[i];
				u := SQRT_2_PI * (x + 0.044715 * x * x * x);
				th := math->tanh(u);
				sech2 := 1.0 - th * th;
				du := SQRT_2_PI * (1.0 + 3.0 * 0.044715 * x * x);
				dgelu := 0.5 * (1.0 + th) + 0.5 * x * sech2 * du;
				aa[i] += g[i] * dgelu;
			}
		}
	OP_TANH =>
		a := hd t.parents;
		if(a.requires_grad) {
			aa := a.grad.a;
			yd := t.data.a;
			for(i := 0; i < len g; i++)
				aa[i] += g[i] * (1.0 - yd[i] * yd[i]);
		}
	OP_LAYERNORM =>
		x := hd t.parents;
		gamma := hd tl t.parents;
		beta := hd tl tl t.parents;
		M := x.data.m;
		N := x.data.n;
		xhat := t.cache1;
		invstd := t.cache2;
		ga := gamma.data.a;
		if(gamma.requires_grad) {
			gg := gamma.grad.a;
			for(i := 0; i < M; i++) {
				base := i * N;
				for(j := 0; j < N; j++)
					gg[j] += g[base + j] * xhat[base + j];
			}
		}
		if(beta.requires_grad) {
			bg := beta.grad.a;
			for(i := 0; i < M; i++) {
				base := i * N;
				for(j := 0; j < N; j++)
					bg[j] += g[base + j];
			}
		}
		if(x.requires_grad) {
			xg := x.grad.a;
			rn := real N;
			for(i := 0; i < M; i++) {
				base := i * N;
				s1 := 0.0;
				s2 := 0.0;
				for(j := 0; j < N; j++) {
					dxh := g[base + j] * ga[j];
					s1 += dxh;
					s2 += dxh * xhat[base + j];
				}
				c := invstd[i] / rn;
				for(j = 0; j < N; j++) {
					dxh := g[base + j] * ga[j];
					xg[base + j] += c * (rn * dxh - s1 - xhat[base + j] * s2);
				}
			}
		}
	OP_SOFTMAX_CE =>
		logits := hd t.parents;
		if(logits.requires_grad) {
			T := logits.data.m;
			V := logits.data.n;
			probs := t.cache1;
			lg := logits.grad.a;
			gs := g[0] / real T;
			for(i := 0; i < T; i++) {
				base := i * V;
				tgt := t.indices[i];
				for(j := 0; j < V; j++) {
					d := probs[base + j];
					if(j == tgt)
						d -= 1.0;
					lg[base + j] += gs * d;
				}
			}
		}
	OP_MSE =>
		pred := hd t.parents;
		target := hd tl t.parents;
		pa := pred.data.a;
		ta := target.data.a;
		c := 2.0 * g[0] / real len pa;
		if(pred.requires_grad) {
			pg := pred.grad.a;
			for(i := 0; i < len pa; i++)
				pg[i] += c * (pa[i] - ta[i]);
		}
		if(target.requires_grad) {
			tg := target.grad.a;
			for(i := 0; i < len pa; i++)
				tg[i] -= c * (pa[i] - ta[i]);
		}
	OP_EMBED =>
		table := hd t.parents;
		if(table.requires_grad) {
			T := len t.indices;
			D := table.data.n;
			tg := table.grad.a;
			for(i := 0; i < T; i++) {
				r := t.indices[i];
				tbase := r * D;
				gbase := i * D;
				for(j := 0; j < D; j++)
					tg[tbase + j] += g[gbase + j];
			}
		}
	OP_CAUSAL_ATTN =>
		q := hd t.parents;
		k := hd tl t.parents;
		v := hd tl tl t.parents;
		T := q.data.m;
		D := q.data.n;
		qa := q.data.a;
		ka := k.data.a;
		va := v.data.a;
		A := t.cache1;
		sc := t.scalar;

		# dV = A^T @ dOut
		if(v.requires_grad) {
			vg := v.grad.a;
			for(i := 0; i < T; i++) {
				gi := i * D;
				for(j := 0; j <= i; j++) {
					w := A[i * T + j];
					vj := j * D;
					for(d := 0; d < D; d++)
						vg[vj + d] += w * g[gi + d];
				}
			}
		}

		# dA[i,j] = dOut[i] . V[j]  (j <= i)
		# dS[i,j] = A[i,j] * (dA[i,j] - sum_k A[i,k]*dA[i,k]) * sc
		if(q.requires_grad || k.requires_grad) {
			qg := q.grad.a;
			kg := k.grad.a;
			dA := array[T] of real;
			for(i := 0; i < T; i++) {
				gi := i * D;
				dot_sum := 0.0;
				for(j := 0; j <= i; j++) {
					vj := j * D;
					s := 0.0;
					for(d := 0; d < D; d++)
						s += g[gi + d] * va[vj + d];
					dA[j] = s;
					dot_sum += A[i * T + j] * s;
				}
				qi := i * D;
				for(j = 0; j <= i; j++) {
					dS := A[i * T + j] * (dA[j] - dot_sum) * sc;
					kj := j * D;
					if(q.requires_grad) {
						for(d := 0; d < D; d++)
							qg[qi + d] += dS * ka[kj + d];
					}
					if(k.requires_grad) {
						for(d := 0; d < D; d++)
							kg[kj + d] += dS * qa[qi + d];
					}
				}
			}
		}
	}
}

Tensor.backward(t: self ref Tensor)
{
	topo := build_topo(t, nil);
	# Reset visited flags so future passes work cleanly
	for(tl1 := topo; tl1 != nil; tl1 = tl tl1)
		(hd tl1).visited = 0;

	for(i := 0; i < len t.grad.a; i++)
		t.grad.a[i] = 1.0;

	for(; topo != nil; topo = tl topo)
		backward_node(hd topo);
}

# --- AdamW Optimizer ----------------------------------------------------

AdamW.new(params: list of ref Tensor, lr, wd: real): ref AdamW
{
	n := len params;
	ms := array[n] of array of real;
	vs := array[n] of array of real;
	i := 0;
	for(pl := params; pl != nil; pl = tl pl) {
		sz := len (hd pl).data.a;
		ms[i] = array[sz] of { * => 0.0 };
		vs[i] = array[sz] of { * => 0.0 };
		i++;
	}
	return ref AdamW(params, ms, vs, 0, lr, 0.9, 0.999, 1e-8, wd);
}

AdamW.zero_grad(opt: self ref AdamW)
{
	for(pl := opt.params; pl != nil; pl = tl pl)
		(hd pl).zero_grad();
}

AdamW.step(opt: self ref AdamW)
{
	opt.t++;
	b1 := opt.beta1;
	b2 := opt.beta2;
	bc1 := 1.0 - math->pow(b1, real opt.t);
	bc2 := 1.0 - math->pow(b2, real opt.t);
	lr := opt.lr;
	wd := opt.wd;
	eps := opt.eps;

	idx := 0;
	for(pl := opt.params; pl != nil; pl = tl pl) {
		p := hd pl;
		pa := p.data.a;
		ga := p.grad.a;
		ma := opt.m[idx];
		va := opt.v[idx];
		for(i := 0; i < len pa; i++) {
			g := ga[i];
			# Decoupled weight decay
			if(wd > 0.0)
				pa[i] *= (1.0 - lr * wd);
			ma[i] = b1 * ma[i] + (1.0 - b1) * g;
			va[i] = b2 * va[i] + (1.0 - b2) * g * g;
			mh := ma[i] / bc1;
			vh := va[i] / bc2;
			pa[i] -= lr * mh / (math->sqrt(vh) + eps);
		}
		idx++;
	}
}

# --- Numerical Gradient Verification ------------------------------------

eval_check_graph(w, b, g, bt, q, k, v: ref Tensor, tgts: array of int): ref Tensor
{
	h1 := add_bias(matmul(q, w), b);
	h2 := gelu(layernorm(h1, g, bt, 1e-5));
	h3 := causal_attn(h2, k, v);
	return softmax_ce(h3, tgts);
}

gradcheck(): int
{
	T := 3;
	D := 4;
	w := param(D, D, 0.3);
	b := zeros_param(1, D);
	g := ones_param(1, D);
	bt := zeros_param(1, D);
	q := param(T, D, 0.3);
	k := param(T, D, 0.3);
	v := param(T, D, 0.3);
	tgts := array[] of { 1, 2, 0 };

	loss := eval_check_graph(w, b, g, bt, q, k, v, tgts);
	loss.backward();

	eps := 1e-5;
	maxerr := 0.0;
	plist := w :: b :: g :: bt :: q :: k :: v :: nil;
	for(pl := plist; pl != nil; pl = tl pl) {
		p := hd pl;
		pa := p.data.a;
		ga := p.grad.a;
		for(i := 0; i < len pa; i++) {
			orig := pa[i];
			pa[i] = orig + eps;
			lp := eval_check_graph(w, b, g, bt, q, k, v, tgts).data.a[0];
			pa[i] = orig - eps;
			lm := eval_check_graph(w, b, g, bt, q, k, v, tgts).data.a[0];
			pa[i] = orig;
			num := (lp - lm) / (2.0 * eps);
			err := math->fabs(num - ga[i]);
			if(err > maxerr)
				maxerr = err;
		}
	}
	print("autograd gradcheck (matmul+bias+layernorm+gelu+causal_attn+softmax_ce): max_err=%.3e\n", maxerr);
	if(maxerr < 1e-4) {
		print("PASS autograd gradcheck\n");
		return 1;
	}
	print("FAIL autograd gradcheck\n");
	return 0;
}
