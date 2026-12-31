implement Nanochat;

#
# nanochat — Pure-Limbo micro-Transformer (mini-GPT-2 / NanoChat)
# built on Ndarray + Autograd (LayerNorm, Causal Self-Attention, GELU MLP,
# Softmax Cross-Entropy, AdamW).
#
# Usage:
#   nanochat [-t] [-d dim] [-l layers] [-b block] [-e steps] [-lr rate] [-g genlen] [-f corpus]
#   -t runs autograd finite-difference gradcheck first.
#

include "sys.m";
	sys: Sys;
	print, sprint: import sys;
include "draw.m";
include "math.m";
	math: Math;
include "rand.m";
	rand: Rand;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "arg.m";
	arg: Arg;
include "ndarray.m";
	np: Ndarray;
	ndarray: import np;
include "autograd.m";
	ag: Autograd;
	Tensor, AdamW: import ag;

Nanochat: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Block: adt {
	ln1_g, ln1_b: ref Tensor;
	wq, wk, wv, wo: ref Tensor;
	ln2_g, ln2_b: ref Tensor;
	w1, b1, w2, b2: ref Tensor;
};

Model: adt {
	vocab:   int;
	dim:     int;
	block:   int;
	nlayer:  int;
	wte:     ref Tensor;
	wpe:     ref Tensor;
	blocks:  array of ref Block;
	lnf_g:   ref Tensor;
	lnf_b:   ref Tensor;
	lm_head: ref Tensor;
	params:  list of ref Tensor;
};

DEFAULT_CORPUS: con
	"inferno is a distributed operating system where every service is a file in a 9p styx namespace. " +
	"plan 9 and inferno mount registries, devices, and agents cleanly over styx. " +
	"limbo channels and processes compose small tools into a unified workspace.\n";

read_file(path: string): string
{
	bio := bufio->open(path, Sys->OREAD);
	if(bio == nil)
		return nil;
	out := "";
	while((ln := bio.gets('\n')) != nil)
		out += ln;
	bio.close();
	return out;
}

build_vocab(text: string): (array of int, array of int, int)
{
	seen := array[256] of { * => -1 };
	itos := array[256] of int;
	v := 0;
	for(i := 0; i < len text; i++) {
		c := text[i] & 16rFF;
		if(seen[c] < 0) {
			seen[c] = v;
			itos[v] = c;
			v++;
		}
	}
	return (seen, itos[0:v], v);
}

encode(text: string, stoi: array of int): array of int
{
	ids := array[len text] of int;
	for(i := 0; i < len text; i++)
		ids[i] = stoi[text[i] & 16rFF];
	return ids;
}

mk_model(vocab, dim, block, nlayer: int): ref Model
{
	m := ref Model;
	m.vocab = vocab;
	m.dim = dim;
	m.block = block;
	m.nlayer = nlayer;

	s := 0.08;
	m.wte = ag->param(vocab, dim, s);
	m.wpe = ag->param(block, dim, s);
	m.lnf_g = ag->ones_param(1, dim);
	m.lnf_b = ag->zeros_param(1, dim);
	m.lm_head = ag->param(dim, vocab, s);

	ps: list of ref Tensor = m.wte :: m.wpe :: m.lnf_g :: m.lnf_b :: m.lm_head :: nil;
	m.blocks = array[nlayer] of ref Block;
	hdim := dim * 2;
	for(i := 0; i < nlayer; i++) {
		blk := ref Block;
		blk.ln1_g = ag->ones_param(1, dim);
		blk.ln1_b = ag->zeros_param(1, dim);
		blk.wq = ag->param(dim, dim, s);
		blk.wk = ag->param(dim, dim, s);
		blk.wv = ag->param(dim, dim, s);
		blk.wo = ag->param(dim, dim, s);
		blk.ln2_g = ag->ones_param(1, dim);
		blk.ln2_b = ag->zeros_param(1, dim);
		blk.w1 = ag->param(dim, hdim, s);
		blk.b1 = ag->zeros_param(1, hdim);
		blk.w2 = ag->param(hdim, dim, s);
		blk.b2 = ag->zeros_param(1, dim);
		m.blocks[i] = blk;
		ps = blk.ln1_g :: blk.ln1_b :: blk.wq :: blk.wk :: blk.wv :: blk.wo ::
			blk.ln2_g :: blk.ln2_b :: blk.w1 :: blk.b1 :: blk.w2 :: blk.b2 :: ps;
	}
	m.params = ps;
	return m;
}

forward(m: ref Model, idx: array of int): ref Tensor
{
	T := len idx;
	pos := array[T] of int;
	for(i := 0; i < T; i++)
		pos[i] = i;

	x := ag->add(ag->embed(m.wte, idx), ag->embed(m.wpe, pos));
	for(l := 0; l < m.nlayer; l++) {
		blk := m.blocks[l];
		h := ag->layernorm(x, blk.ln1_g, blk.ln1_b, 1e-5);
		q := ag->matmul(h, blk.wq);
		k := ag->matmul(h, blk.wk);
		v := ag->matmul(h, blk.wv);
		attn := ag->matmul(ag->causal_attn(q, k, v), blk.wo);
		x = ag->add(x, attn);

		h2 := ag->layernorm(x, blk.ln2_g, blk.ln2_b, 1e-5);
		ff := ag->add_bias(ag->matmul(ag->gelu(ag->add_bias(ag->matmul(h2, blk.w1), blk.b1)), blk.w2), blk.b2);
		x = ag->add(x, ff);
	}
	xf := ag->layernorm(x, m.lnf_g, m.lnf_b, 1e-5);
	return ag->matmul(xf, m.lm_head);
}

sample_next(logits: ndarray, row: int, temp: real): int
{
	V := logits.n;
	base := row * V;
	a := logits.a;
	mx := a[base];
	for(j := 1; j < V; j++)
		if(a[base + j] > mx)
			mx = a[base + j];
	probs := array[V] of real;
	s := 0.0;
	for(j = 0; j < V; j++) {
		e := math->exp((a[base + j] - mx) / temp);
		probs[j] = e;
		s += e;
	}
	r := real rand->rand(1000000) / 1000000.0 * s;
	acc := 0.0;
	for(j = 0; j < V; j++) {
		acc += probs[j];
		if(r <= acc)
			return j;
	}
	return V - 1;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	rand = load Rand Rand->PATH;
	bufio = load Bufio Bufio->PATH;
	arg = load Arg Arg->PATH;
	np = load Ndarray Ndarray->PATH;
	ag = load Autograd Autograd->PATH;
	if(ag == nil) {
		sys->fprint(sys->fildes(2), "nanochat: cannot load %s: %r\n", Autograd->PATH);
		raise "fail:load";
	}
	np->init();
	ag->init();
	rand->init(42);

	do_check := 0;
	dim := 24;
	nlayer := 1;
	block := 16;
	steps := 80;
	lr := 0.03;
	genlen := 48;
	corpus_path := "";

	arg->init(args);
	arg->setusage("nanochat [-t] [-d dim] [-l layers] [-b block] [-e steps] [-r lr] [-g genlen] [-f corpus]");
	while((o := arg->opt()) != 0) {
		case o {
		't' =>	do_check = 1;
		'd' =>	dim = int arg->earg();
		'l' =>	nlayer = int arg->earg();
		'b' =>	block = int arg->earg();
		'e' =>	steps = int arg->earg();
		'r' =>	lr = real arg->earg();
		'g' =>	genlen = int arg->earg();
		'f' =>	corpus_path = arg->earg();
		* =>	arg->usage();
		}
	}

	if(do_check) {
		if(!ag->gradcheck())
			raise "fail:gradcheck";
	}

	corpus := DEFAULT_CORPUS;
	if(corpus_path != "") {
		c := read_file(corpus_path);
		if(c != nil && len c > block + 2)
			corpus = c;
	}

	(stoi, itos, vocab) := build_vocab(corpus);
	data := encode(corpus, stoi);
	if(block >= len data - 1)
		block = len data - 2;

	m := mk_model(vocab, dim, block, nlayer);
	nparams := 0;
	for(pl := m.params; pl != nil; pl = tl pl)
		nparams += len (hd pl).data.a;
	print("nanochat: vocab=%d dim=%d layers=%d block=%d params=%d steps=%d lr=%.4f\n",
		vocab, dim, nlayer, block, nparams, steps, lr);

	opt := AdamW.new(m.params, lr, 0.01);
	maxstart := len data - block - 1;
	t0 := sys->millisec();
	first_loss := 0.0;
	last_loss := 0.0;

	for(step := 1; step <= steps; step++) {
		st := rand->rand(maxstart + 1);
		x := data[st : st + block];
		y := data[st + 1 : st + 1 + block];

		opt.zero_grad();
		logits := forward(m, x);
		loss := ag->softmax_ce(logits, y);
		lv := loss.data.a[0];
		if(step == 1)
			first_loss = lv;
		last_loss = lv;
		loss.backward();
		opt.step();

		if(step == 1 || step == steps || step % 20 == 0)
			print("step %3d/%d  loss=%.4f  elapsed=%.1fs\n",
				step, steps, lv, real (sys->millisec() - t0) / 1000.0);
	}

	# Generate sample continuation starting from beginning of corpus
	ctx := array[block] of int;
	initlen := 8;
	if(initlen > block) initlen = block;
	for(i := 0; i < initlen; i++)
		ctx[i] = data[i];
	curlen := initlen;
	out := "";
	for(i = 0; i < initlen; i++)
		out[len out] = itos[ctx[i]];

	for(g := 0; g < genlen; g++) {
		window := ctx[0:curlen];
		logits := forward(m, window);
		nxt := sample_next(logits.data, curlen - 1, 0.7);
		out[len out] = itos[nxt];
		if(curlen < block) {
			ctx[curlen++] = nxt;
		} else {
			for(j := 0; j < block - 1; j++)
				ctx[j] = ctx[j + 1];
			ctx[block - 1] = nxt;
		}
	}
	print("nanochat: loss %.4f -> %.4f\n", first_loss, last_loss);
	print("sample: %s\n", out);
}
