module arxmodel

import flatxml
import flatxml.xsd
import os

// The specification's merge (the default policy) against the automat profile, each behaviour on
// synthetic documents of the test schema.

// lib_files writes documents, each a library whose shelf Fiction holds `shelf` (written in the
// shelf's content order) after `before` at the library's top, and loads them.
fn lib_files(name string, docs ...[]string) &Model {
	dir := os.join_path(os.temp_dir(), 'arxmodel_spec_${os.getpid()}', name)
	os.mkdir_all(dir) or { panic(err) }
	for k, d in docs {
		os.write_file(os.join_path(dir, '${k}.arxml'), '<?xml version="1.0" encoding="UTF-8"?>
<LIBRARY xmlns="urn:arxmodel:test:lib" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="urn:arxmodel:test:lib LIB_1.xsd">
${d[0]}<SHELVES><SHELF><SHORT-NAME>Fiction</SHORT-NAME>${d[1]}</SHELF></SHELVES>
</LIBRARY>') or {
			panic(err)
		}
	}
	return load([dir]) or { panic(err) }
}

fn checked_by(m &Model, p Policy) Checked {
	sc := compile_schemas(m, os.join_path(@VMODROOT, 'testdata', 'schemas'), policy: p)
	return check(m, sc, skip_xml: true, skip_references: true, skip_multiplicity: true) or {
		panic(err)
	}
}

fn count_named(c Checked, name string) int {
	mut n := 0
	for i in 0 .. c.view.len() {
		if c.view.node(u32(i)).name() == name {
			n++
		}
	}
	return n
}

fn test_items_named_by_the_role_alone_are_copied() {
	// [TPS_GST_00417]: a multi-valued role whose split key is the role alone
	copy := '<COPIES><COPY><EDITION>1</EDITION></COPY></COPIES>'
	m := lib_files('copy', ['', copy], ['', copy])
	assert count_named(checked_by(m, default_policy()), 'COPY') == 2
	assert count_named(checked_by(m, automat_policy()), 'COPY') == 1
}

fn test_primitive_values_are_copied_duplicates_kept() {
	// [TPS_GST_00449]: every value of every fragment, duplicates too
	tag := '<ITEMS><BOOK><SHORT-NAME>Dune</SHORT-NAME><TAG-SET><TAG>a</TAG></TAG-SET></BOOK></ITEMS>'
	m := lib_files('tags', ['', tag], ['', tag])
	assert count_named(checked_by(m, default_policy()), 'TAG') == 2
	assert count_named(checked_by(m, automat_policy()), 'TAG') == 1
}

fn test_a_non_splittable_role_repeats_identically() {
	// [constr_2524], [TPS_GST_00447]: PALLETS is not splittable
	pallets := fn (what string) string {
		return '<ITEMS><BOOK><SHORT-NAME>Dune</SHORT-NAME><PALLETS><PALLET><CONTENTS><ITEM>${what}</ITEM></CONTENTS></PALLET></PALLETS></BOOK></ITEMS>'
	}
	same := lib_files('same', ['', pallets('sand')], ['', pallets('sand')])
	c := checked_by(same, default_policy())
	assert count_named(c, 'PALLET') == 1 && !c.findings.any(it.layer == .merge)
	differ := lib_files('differ', ['', pallets('sand')], ['', pallets('spice')])
	d := checked_by(differ, default_policy())
	assert d.findings.filter(it.kind == 'repeated_differs').map(it.path) == ['/Fiction/Dune#PALLETS']
	// a document's own duplicates stay: identical items of one document are two
	twice := lib_files('twice', ['',
		pallets('sand').replace('</PALLET>', '</PALLET><PALLET><CONTENTS><ITEM>sand</ITEM></CONTENTS></PALLET>')])
	assert count_named(checked_by(twice, default_policy()), 'PALLET') == 2
	// automat: each kept, nothing said
	a := checked_by(differ, automat_policy())
	assert !a.findings.any(it.kind == 'repeated_differs')
}

fn test_an_ordered_role_repeats_identically_in_its_order() {
	// NOTES is ordered and not splittable: a second document may repeat it, item for item
	notes := fn (items []string) string {
		mut out := '<NOTES>'
		for x in items {
			out += '<NOTE>${x}</NOTE>'
		}
		return out + '</NOTES>'
	}
	ab := notes(['a', 'b'])
	same := lib_files('ordered_same', ['', ab], ['', ab])
	c := checked_by(same, default_policy())
	assert count_named(c, 'NOTE') == 2 && !c.findings.any(it.layer == .merge)
	// the same items in another order, and a list one item longer, are given differently
	for k, other in [notes(['b', 'a']), notes(['a', 'b', 'c'])] {
		differ := lib_files('ordered_differ_${k}', ['', ab], ['', other])
		d := checked_by(differ, default_policy()).findings.filter(it.layer == .merge)
		assert d.map(it.kind) == ['repeated_differs'], d.map(it.str()).str()
		assert d[0].path == '/Fiction#NOTES' && d[0].message.contains('an ordered role')
		// the fragments that give it, one a document
		assert d[0].at.len == 2
	}
	// where repetitions are copied, an ordered role in two documents is a split as before
	a := checked_by(same, automat_policy()).findings.filter(it.layer == .merge)
	assert a.map(it.kind) == ['ordered_split']
}

// checked_by_rules checks documents with no schema, by flatxml rule text.
fn checked_by_rules(name string, rules string, docs []string) Checked {
	dir := os.join_path(os.temp_dir(), 'arxmodel_spec_${os.getpid()}', name)
	os.mkdir_all(dir) or { panic(err) }
	for k, d in docs {
		os.write_file(os.join_path(dir, '${k}.arxml'), d) or { panic(err) }
	}
	m := load([dir]) or { panic(err) }
	flat := Flat{
		rules: flatxml.parse_rules(rules) or { panic(err) }
	}
	return check_with(m, flat, 'rules', default_policy().settings(), default_policy(), CheckOptions{
		skip_references: true
	}) or { panic(err) }
}

fn test_an_ordered_role_split_by_key_is_a_split_only_where_documents_differ() {
	// STEPS is ordered and its steps of one name are one step, as a splittable ordered role's
	rules := 'RECIPE SHORT-NAME single merge\nRECIPE STEPS single merge\nSTEPS STEP key=SHORT-NAME merge ordered\nSTEP MINUTES single merge\n'
	recipe := fn (steps string) string {
		return '<RECIPE><SHORT-NAME>Stew</SHORT-NAME><STEPS>${steps}</STEPS></RECIPE>'
	}
	chop := '<STEP UUID="1"><SHORT-NAME>chop</SHORT-NAME><MINUTES>5</MINUTES></STEP>'
	boil := '<STEP><SHORT-NAME>boil</SHORT-NAME><MINUTES>40</MINUTES></STEP>'
	// every document gives the same steps in the same order (an attribute not compared aside)
	same := checked_by_rules('steps_same', rules, [recipe(chop + boil),
		recipe(chop.replace('"1"', '"2"') + boil), recipe(chop + boil)])
	assert count_named(same, 'STEP') == 2 && !same.findings.any(it.layer == .merge)
	// another order, a step more: the order, or what the merge left out, is not what every
	// document says
	for k, other in [boil + chop, chop + boil + boil.replace('boil', 'serve')] {
		c := checked_by_rules('steps_differ_${k}', rules, [recipe(chop + boil), recipe(other)])
		found := c.findings.filter(it.layer == .merge)
		assert found.map(it.kind) == ['ordered_split'], found.map(it.str()).str()
		assert found[0].what == 'STEP' && found[0].at.len == 1 + other.count('<STEP')
	}
	// the same steps in the same order, one with other content: one list, the step's own finding
	v := checked_by_rules('steps_value', rules, [recipe(chop + boil),
		recipe(chop + boil.replace('40', '45'))])
	vf := v.findings.filter(it.layer == .merge)
	assert vf.map(it.kind) == ['value_differs'], vf.map(it.str()).str()
	assert vf[0].what == 'MINUTES' && count_named(v, 'STEP') == 2
	// steps that are not merged by key stay a split, alike or not
	each := rules.replace('key=SHORT-NAME merge ordered', 'ordered')
	e := checked_by_rules('steps_each', each, [recipe(chop + boil), recipe(chop + boil)])
	assert e.findings.filter(it.layer == .merge).map(it.kind) == ['ordered_split']
}

fn test_an_element_the_policy_names_is_in_every_fragment() {
	// a single-valued role given by one document and not by the other: what a split is, unless
	// the policy names the element
	motto := '<MOTTO>read</MOTTO>'
	m := lib_files('not_in_all', ['', motto], ['', ''])
	assert !checked_by(m, default_policy()).findings.any(it.layer == .merge)
	mut p := default_policy()
	p.in_every_fragment = ['MOTTO', 'BOOK', 'OPENING-HOURS']
	d := checked_by(m, p).findings.filter(it.layer == .merge)
	assert d.map(it.kind) == ['not_in_all'], d.map(it.str()).str()
	assert d[0].what == 'MOTTO' && d[0].path == '/Fiction#MOTTO'
	assert d[0].message == 'given by 1 of the 2 fragments of its SHELF, not by the one at the last place'
	// its own place, then the shelf without it
	assert d[0].at.len == 2 && d[0].at[0].contains('0.arxml:') && d[0].at[1].contains('1.arxml:')
	assert d[0].severity == .error
	// given by both, it is in all
	both := lib_files('in_all', ['', motto], ['', motto])
	assert !checked_by(both, p).findings.any(it.layer == .merge)
	// an element that is no role is kept apart from every other: in one fragment by its nature
	hours := '<OPENING-HOURS>9-17</OPENING-HOURS>'
	no_role := lib_files('no_role_not_in_all', ['', hours], ['', hours])
	assert !checked_by(no_role, p).findings.any(it.layer == .merge)
	// an item of a list is in every fragment of the list: one that a document leaves out is not
	book := fn (name string) string {
		return '<BOOK><SHORT-NAME>${name}</SHORT-NAME></BOOK>'
	}
	items := lib_files('item_not_in_all', ['', '<ITEMS>${book('Dune')}${book('Emma')}</ITEMS>'], [
		'',
		'<ITEMS>${book('Dune')}</ITEMS>',
	])
	c := checked_by(items, p).findings.filter(it.layer == .merge)
	assert c.map(it.kind) == ['not_in_all'] && c[0].path == '/Fiction/Emma', c.map(it.str()).str()
	assert c[0].message.contains('fragments of its ITEMS')
	// the severity is the policy's, by kind or by element
	p.severities['merge.not_in_all'] = .warning
	p.severities['merge.not_in_all:BOOK'] = .ignore
	assert checked_by(m, p).findings.filter(it.layer == .merge).map(it.severity) == [
		Severity.warning,
	]
	assert checked_by(items, p).findings.filter(it.layer == .merge).map(it.severity) == [
		Severity.ignore,
	]
}

fn test_a_structured_comment_is_not_compared() {
	// [TPS_GST_00382]: FILE-NOTE is an atpStructuredComment
	m := lib_files('note', ['<FILE-NOTE>one</FILE-NOTE>', ''], [
		'<FILE-NOTE>two</FILE-NOTE>',
		'',
	])
	assert !checked_by(m, default_policy()).findings.any(it.kind == 'value_differs')
	assert checked_by(m, automat_policy()).findings.any(it.kind == 'value_differs'
		&& it.path == '#LIBRARY/FILE-NOTE')
}

fn test_items_of_several_types_take_the_union_of_their_keys() {
	// [TPS_GST_00416], under single_values keys so the types' keys differ
	s := xsd.load(os.join_path(@VMODROOT, 'testdata', 'schemas', 'LIB_1', 'LIB_1.xsd'))!
	mut p := automat_policy()
	per_kind := read_rules_with(s, p)
	p.abstract_items = .@union
	unioned := read_rules_with(s, p)
	keys := fn (rs &RuleSet, item string) []string {
		for r in rs.rules {
			for it in r.items {
				if it.element == item {
					return it.key.map(it.str())
				}
			}
		}
		return []
	}
	assert keys(per_kind, 'DISC') == ['TITLE'] && keys(per_kind, 'TAPE') == ['LABEL-TEXT']
	assert keys(unioned, 'DISC') == ['TITLE', 'LABEL-TEXT'] && keys(unioned, 'TAPE') == [
		'TITLE',
		'LABEL-TEXT',
	]
}

fn test_absent_keys_stay_apart_by_the_specification() {
	// [TPS_GST_00417]: a LOAN with no key part in each of two files
	mut m := load([os.join_path(@VMODROOT, 'testdata', 'absent')])!
	assert count_named(checked_by(m, default_policy()), 'LOAN') == 2
	assert count_named(checked_by(m, automat_policy()), 'LOAN') == 1
}

fn test_a_rules_file_keeps_what_the_policy_made() {
	m := lib_files('rules', ['', ''])
	p := default_policy()
	sc := compile_schemas(m, os.join_path(@VMODROOT, 'testdata', 'schemas'), policy: p)
	flat, name := governing_flat(sc)!
	assert flat.repeat_rules.len > 0 && flat.ignored_content == ['FILE-NOTE']
	u := sc.uses.filter(it.name == name)[0]
	text := format_rules(flat, provenance(u, p), p.settings())!
	back, pv, _ := parse_rules_file(text)!
	assert back.repeat_rules == flat.repeat_rules && back.ignored_content == flat.ignored_content
	// parenthesised: V 26dcf9e scans && 'c d' as a lifetime (vlang/v#33197)
	assert ('item_itself copy' in pv.policy) && ('file_info_comment ignore' in pv.policy)
	// the merge settings a rules file carries come back: its namespace, and !written — and the
	// namespace is a `!local` setting, so flatxml reading the file alone merges as arxmodel does
	assert back.rules.local_ns == u.ns
	assert text.contains('\n!local ${u.ns}\n')
	assert flatxml.parse_rules(text)!.local_ns == u.ns
	mut written := flat
	written.rules = flatxml.RuleSet{
		...flat.rules
		written_order: true
	}
	back2, _, _ := parse_rules_file(format_rules(written, provenance(u, p), p.settings())!)!
	assert back2.rules.written_order
}

fn test_each_node_by_the_rule_applied_to_it() {
	// TAG under the shelf's TAG-SET (TagsA: not splittable) and under a book's (TagsB:
	// splittable) share the parent name TAG-SET; only the shelf's must repeat identically
	tags := fn (shelf string, book string) string {
		return '<ITEMS><BOOK><SHORT-NAME>Dune</SHORT-NAME><TAG-SET><TAG>${book}</TAG></TAG-SET></BOOK></ITEMS><TAG-SET><TAG>${shelf}</TAG></TAG-SET>'
	}
	books := lib_files('books', ['', tags('a', 'x')], ['', tags('a', 'y')])
	assert !checked_by(books, default_policy()).findings.any(it.layer == .merge)
	// the shelf's is ordered too: repeated with another tag, it is given differently
	shelves := lib_files('shelves', ['', tags('a', 'x')], ['', tags('b', 'x')])
	c := checked_by(shelves, default_policy()).findings.filter(it.layer == .merge)
	assert c.map(it.kind) == ['repeated_differs'] && c[0].path == '/Fiction#TAG-SET'
}

fn test_content_hashes() {
	mut ch := new_content_hashes(['UUID'], Naming{})
	hash := fn [mut ch] (xml string) u64 {
		d := flatxml.parse_string(xml) or { panic(err) }
		return ch.hash(d.root_node())
	}
	// mixed content: the text beside the children counts
	assert hash('<A>x<B/></A>') != hash('<A>y<B/></A>')
	assert hash('<A>x<B/></A>') != hash('<A><B/>x</A>')
	// attributes in any order, those that may differ left out, indentation no text
	assert hash('<A p="1" q="2"/>') == hash('<A q="2" p="1"/>')
	assert hash('<A UUID="1"/>') == hash('<A UUID="2"/>')
	assert hash('<A>\n  <B>1</B>\n</A>') == hash('<A><B>1</B></A>')
	assert hash('<A><B>1</B></A>') != hash('<A><B>2</B></A>')
}

fn test_content_hashes_name_elements_as_the_merge_does() {
	mut ch := new_content_hashes([], Naming{
		ns: 'urn:m'
	})
	hash := fn [mut ch] (xml string) u64 {
		mut d := flatxml.parse_string(xml) or { panic(err) }
		d.resolve_namespaces() or { panic(err) }
		return ch.hash(d.root_node())
	}
	// the model's namespace by local names, whatever the prefix; another namespace as written
	assert hash('<A xmlns="urn:m"><B>1</B></A>') == hash('<m:A xmlns:m="urn:m"><m:B>1</m:B></m:A>')
	assert hash('<A xmlns="urn:m"><B>1</B></A>') != hash('<A xmlns="urn:m" xmlns:e="urn:e"><e:B>1</e:B></A>')
	// an attribute in a namespace by its expanded name, whatever its prefix
	assert hash('<A xmlns="urn:m" xmlns:p="urn:x" p:id="1"/>') == hash('<A xmlns="urn:m" xmlns:q="urn:x" q:id="1"/>')
}

fn test_an_attribute_ignored_by_one_spelling_is_left_out_of_every_hash() {
	// p:id is ignored; q:id, bound to the same URI, is that attribute too
	mk := fn (xml string) &flatxml.Doc {
		mut d := flatxml.parse_string(xml) or { panic(err) }
		d.resolve_namespaces() or { panic(err) }
		return d
	}
	mut a := mk('<A xmlns="urn:m" xmlns:p="urn:x" p:id="1"/>')
	mut b := mk('<A xmlns="urn:m" xmlns:q="urn:x" q:id="2"/>')
	mut set := flatxml.DocSet.new()
	set.add(mut a)
	set.add(mut b)
	m := &Model{
		set: set
	}
	mut ch := new_content_hashes(['p:id'], Naming{
		ns: 'urn:m'
	})
	ch.observe_ignored([m])
	assert ch.hash(set.docs[0].root_node()) == ch.hash(set.docs[1].root_node())
}

fn test_an_item_keyed_by_content_is_shown_by_its_place() {
	pallets := '<ITEMS><BOOK><SHORT-NAME>Dune</SHORT-NAME><PALLETS><PALLET><CONTENTS><ITEM>a</ITEM></CONTENTS></PALLET><PALLET><CONTENTS><ITEM>b</ITEM></CONTENTS></PALLET></PALLETS></BOOK></ITEMS>'
	c := checked_by(lib_files('places', ['', pallets]), default_policy())
	mut paths := []string{}
	for i in 0 .. c.view.len() {
		n := c.view.node(u32(i))
		if n.name() == 'PALLET' {
			paths << merged_path(n, c.index)
		}
	}
	assert paths == ['/Fiction/Dune#PALLETS/PALLET[#1]', '/Fiction/Dune#PALLETS/PALLET[#2]']
}

fn test_case_only_is_about_short_names() {
	// two settings whose definitions differ in case: not short names, nothing said
	p := parse_policy(default_policy_text.replace('item_identity = { "EcucContainerValue.parameterValue" = "definition", "EcucContainerValue.referenceValue" = "definition" }',
		'item_identity = { "Shelf.setting" = "definition" }'))!
	m := lib_files('defs', ['',
		'<SETTINGS><SETTING><DEFINITION-REF>/d/x</DEFINITION-REF><VALUE>1</VALUE></SETTING><SETTING><DEFINITION-REF>/D/X</DEFINITION-REF><VALUE>1</VALUE></SETTING></SETTINGS>'])
	assert !checked_by(m, p).findings.any(it.kind == 'case_only')
}

fn test_a_parent_written_twice_may_repeat_the_role() {
	// one document writes the book twice, each with the same pallets: allowed
	pallets := '<PALLETS><PALLET><CONTENTS><ITEM>a</ITEM></CONTENTS></PALLET></PALLETS>'
	twice := '<ITEMS><BOOK><SHORT-NAME>Dune</SHORT-NAME>${pallets}</BOOK></ITEMS></SHELF><SHELF><SHORT-NAME>Fiction</SHORT-NAME><ITEMS><BOOK><SHORT-NAME>Dune</SHORT-NAME>${pallets}</BOOK></ITEMS>'
	c := checked_by(lib_files('twice_parent', ['', twice]), default_policy())
	assert !c.findings.any(it.kind in ['collision', 'repeated_differs']), c.findings.map(it.str()).str()
}

fn test_merge3_keeps_ours_in_a_structured_comment() {
	dir := os.join_path(@VMODROOT, 'testdata', 'schemas')
	base := lib_files('n_base', ['<FILE-NOTE>base</FILE-NOTE>', ''])
	ours := lib_files('n_ours', ['<FILE-NOTE>ours</FILE-NOTE>', ''])
	theirs := lib_files('n_theirs', ['<FILE-NOTE>theirs</FILE-NOTE>', ''])
	for p in [default_policy(), automat_policy()] {
		r := ruling_by_schema([base, ours, theirs], dir, p, CheckOptions{})!
		b, o, t := r.read(base)!, r.read(ours)!, r.read(theirs)!
		m := r.merge3(&b, &o, &t)!
		assert m.conflicts.len == if p.ignore_structured { 0 } else { 1 }
	}
}

fn test_union_keeps_the_types_whose_key_resolved() {
	// MEDIA's DISC has a TITLE, its TAPE none: identified by a role only DISC has
	s := xsd.load(os.join_path(@VMODROOT, 'testdata', 'schemas', 'LIB_1', 'LIB_1.xsd'))!
	mut p := default_policy()
	p.item_identity = {
		'Shelf.medium': 'title'
	}
	rs := read_rules_with(s, p)
	for r in rs.rules {
		if r.element == 'MEDIA' {
			disc := r.items.filter(it.element == 'DISC')[0]
			tape := r.items.filter(it.element == 'TAPE')[0]
			assert !disc.key_lost && disc.key.map(it.str()) == ['TITLE']
			assert tape.key_lost
		}
	}
}

fn test_case_only_leaves_out_a_shelf_missing_its_key() {
	dir := os.join_path(os.temp_dir(), 'arxmodel_spec_${os.getpid()}', 'cases')
	os.mkdir_all(dir)!
	os.write_file(os.join_path(dir, 'a.arxml'), '<?xml version="1.0" encoding="UTF-8"?>
<LIBRARY xmlns="urn:arxmodel:test:lib" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="urn:arxmodel:test:lib LIB_1.xsd">
<SHELVES><SHELF><SHORT-NAME>Fiction</SHORT-NAME></SHELF><SHELF><SHORT-NAME>fiction</SHORT-NAME></SHELF><SHELF/></SHELVES>
</LIBRARY>')!
	c := checked_by(load([dir])!, default_policy())
	co := c.findings.filter(it.kind == 'case_only')
	assert co.len == 1 && co[0].message == 'short names that differ only in case: Fiction, fiction'
	assert co[0].at.len == 2
}

fn test_content_key_writes_what_interpolation_does() {
	for parent in ['', 'P', 'SOME-PARENT'] {
		for h in [u64(0), 0xabcdef, 0xffffffffffffffff] {
			for before in [0, 1, 9, 10, 123456] {
				assert content_key(parent, h, before) == '${content_mark}${parent}\x1f${h:016x}\x1f${before}'
			}
		}
	}
}

fn test_key_part_is_what_split_gives() {
	for key in ['', 'a', 'a\x1fb', '\x1fb', 'a\x1f', 'a\x1fb\x1fc', '\x1f\x1f'] {
		for part in 0 .. 4 {
			assert key_part(key, part) == (key.split('\x1f')[part] or { '' }), '${key} ${part}'
		}
	}
	assert fold_cmp('Abc', 'aBC') == 0 && fold_cmp('a', 'B') < 0 && fold_cmp('b', 'A') > 0
}
