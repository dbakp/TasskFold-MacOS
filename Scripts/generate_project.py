#!/usr/bin/env python3
"""Retired. Do not use.

The checked-in Taskfold.xcodeproj (project.pbxproj, the shared scheme and
Taskfold.xctestplan) is the source of truth and is edited by hand. The old generator
dropped Brand.swift/BrandColor.swift from the widget target, reshuffled object IDs and
wrote a scheme without the test plan. Use Scripts/project_variants.py when a copy without
the widget/share extension is needed.
"""
import sys

sys.exit("Scripts/generate_project.py is retired: edit Taskfold.xcodeproj/project.pbxproj by hand "
         "(see README.md); Scripts/project_variants.py derives widget-free copies.")
