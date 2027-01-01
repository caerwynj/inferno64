Yaml: module
{
	PATH: con "/dis/lib/yaml.dis";

	Prop: adt {
		key: string;
		vals: list of string;	# 1 element for scalar, N elements for sequence
	};

	init: fn();
	parse: fn(text: string): list of ref Prop;
	frontmatter: fn(md: string): (list of ref Prop, string);
	get: fn(props: list of ref Prop, key: string): list of string;
	getone: fn(props: list of ref Prop, key: string): string;
};
