#!/bin/bash
# Simple YAML syntax checker for ElastAlert rules
# Usage: ./test-yaml-syntax.sh
# Checks all .yaml files in rules/ directory for valid YAML syntax

RULES_DIR="./rules"
ERRORS=0

echo "Checking YAML syntax in ${RULES_DIR}/ ..."
echo "----------------------------------------"

# Check if Python and PyYAML are available
if ! python3 -c "import yaml" 2>/dev/null; then
    echo "ERROR: Python3 with PyYAML not found. Install with: pip install pyyaml"
    exit 1
fi

# Check each YAML file
for file in "${RULES_DIR}"/*.yaml; do
    if [ -f "$file" ]; then
        FILENAME=$(basename "$file")
        if python3 -c "import yaml; yaml.safe_load(open('$file'))" 2>/dev/null; then
            echo "✓ ${FILENAME}: Valid YAML"
        else
            echo "✗ ${FILENAME}: INVALID YAML"
            ERRORS=$((ERRORS + 1))
        fi
    fi
done

echo "----------------------------------------"
if [ $ERRORS -eq 0 ]; then
    echo "All rule files have valid YAML syntax."
    exit 0
else
    echo "Found $ERRORS file(s) with YAML syntax errors."
    exit 1
fi
