#!/usr/bin/env python3
"""Add source files to an Xcode project without opening Xcode.

    scripts/xcodeproj-add.py PROJECT.pbxproj --target Backend --sibling Job.m \
        imageoptim/Backend/OutputLocation.m imageoptim/Backend/OutputLocation.h

Each file is added to the same group as --sibling (a file already in the
project), and compilable files (.m .c .swift) are added to the target's
Sources build phase. Resources (.xib .strings .png …) are added to the
Resources phase with --resources. Running it twice is harmless.
"""
import argparse
import hashlib
import os
import re
import sys

FILE_TYPES = {
    '.m': 'sourcecode.c.objc', '.h': 'sourcecode.c.h', '.c': 'sourcecode.c.c',
    '.swift': 'sourcecode.swift', '.xib': 'file.xib', '.strings': 'text.plist.strings',
    '.png': 'image.png', '.plist': 'text.plist.xml', '.json': 'text.json',
    '.xcassets': 'folder.assetcatalog', '.html': 'text.html', '.css': 'text.css',
}
COMPILED = {'.m', '.c', '.swift'}


def make_id(seed):
    return hashlib.md5(seed.encode()).hexdigest()[:24].upper()


def find_target_phase(s, target, isa):
    m = re.search(r'\n\t\t(\w+) /\* %s \*/ = \{\n\t\t\tisa = PBXNativeTarget;.*?buildPhases = \((.*?)\);' % re.escape(target), s, re.S)
    if not m:
        sys.exit('target %s not found' % target)
    for pid in re.findall(r'(\w+) /\*', m.group(2)):
        if re.search(r'\n\t\t%s /\* [^*]+ \*/ = \{\n\t\t\tisa = %s;' % (pid, isa), s):
            return pid
    sys.exit('target %s has no %s' % (target, isa))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('project')
    ap.add_argument('--target', action='append', default=[])
    ap.add_argument('--sibling', required=True)
    ap.add_argument('--resources', action='store_true')
    ap.add_argument('--prefix', help="path of the files relative to the sibling's group (default: the sibling's own directory)")
    ap.add_argument('files', nargs='+')
    a = ap.parse_args()

    s = open(a.project).read()
    sib = re.search(r'\n\t\t(\w+) /\* %s \*/ = \{isa = PBXFileReference;' % re.escape(a.sibling), s)
    if not sib:
        sys.exit('sibling %s not found' % a.sibling)
    sib_id = sib.group(1)
    sib_line = s[sib.start():s.index('\n', sib.end())]
    sib_path = re.search(r'path = ("[^"]*"|[^;]*);', sib_line).group(1).strip('"')
    # Siblings may be referenced as "Backend/Job.m" from a group without a path.
    prefix = os.path.dirname(sib_path) if a.prefix is None else a.prefix
    grp = re.search(r'\n\t\t(\w+) /\* [^*]* \*/ = \{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = \((?:(?!\);).)*?%s /\*' % sib_id, s, re.S)
    if not grp:
        sys.exit('group of %s not found' % a.sibling)
    grp_id = grp.group(1)

    for path in a.files:
        name = os.path.basename(path)
        ext = os.path.splitext(name)[1]
        if re.search(r'/\* %s \*/ = \{isa = PBXFileReference;' % re.escape(name), s):
            print('already present:', name)
            continue
        ref = make_id('ref:' + path)
        ftype = FILE_TYPES.get(ext, 'text')
        s = s.replace('/* Begin PBXFileReference section */\n',
                      '/* Begin PBXFileReference section */\n\t\t%s /* %s */ = {isa = PBXFileReference; fileEncoding = 4; lastKnownFileType = %s; %spath = %s; sourceTree = "<group>"; };\n'
                      % (ref, name, ftype, ('name = %s; ' % name) if prefix else '', os.path.join(prefix, name)), 1)
        s = re.sub(r'(\n\t\t%s /\* [^*]* \*/ = \{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = \(\n)' % grp_id,
                   lambda m: m.group(1) + '\t\t\t\t%s /* %s */,\n' % (ref, name), s, 1)
        phase_isa = 'PBXSourcesBuildPhase' if ext in COMPILED else ('PBXResourcesBuildPhase' if a.resources else None)
        if phase_isa:
            phase_name = 'Sources' if ext in COMPILED else 'Resources'
            for target in a.target:
                phase = find_target_phase(s, target, phase_isa)
                bf = make_id('build:%s:%s' % (target, path))
                s = s.replace('/* Begin PBXBuildFile section */\n',
                              '/* Begin PBXBuildFile section */\n\t\t%s /* %s in %s */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n'
                              % (bf, name, phase_name, ref, name), 1)
                s = re.sub(r'(\n\t\t%s /\* [^*]* \*/ = \{\n\t\t\tisa = %s;\n(?:\t\t\t\w+ = [^\n]*\n)*?\t\t\tfiles = \(\n)' % (phase, phase_isa),
                           lambda m: m.group(1) + '\t\t\t\t%s /* %s in %s */,\n' % (bf, name, phase_name), s, 1)
        print('added', name)
    open(a.project, 'w').write(s)


if __name__ == '__main__':
    main()
