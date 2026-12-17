#!/usr/bin/env bash
# Regression test for LAMMPS Pair C++ ABI compatibility between libdeepmd_lmp
# and conda-forge's liblammps.
#
# In particular, conda-forge's lammps 2025.07.22 builds >=5 insert `eflag_only`
# between `eflag_atom` and `vflag_either` in Pair (via grace.patch).  The
# standard `in.lammps` smoke test runs with `newton on`, where global pressure
# uses VIRIAL_FDOTR and leaves `vflag_global == 0`, so it does not exercise
# `vflag_global`, `vflag_atom`, or `cvflag_atom` offsets.
#
# These three `run 0` checks run on CPU without requiring a GPU and validate
# all three virial flag offsets bidirectionally:
#   1. `newton off` + global `press` (`vflag_global != 0`, `vflag_atom == 0`)
#      must succeed (catches `vflag_global` being misread as `vflag_atom`, as
#      well as `cvflag_atom` reading non-zero `ncoultablebits`).
#   2. `compute centroid/stress/atom` (`cvflag_atom != 0`, `vflag_atom == 0`)
#      must succeed.
#   3. `compute stress/atom` (`vflag_atom != 0`) must fail with DeePMD-kit's
#      expected 6-element atomic virial diagnostic.
set -euo pipefail

write_base_input() {
    local dst="$1"
    cat > "${dst}" <<'EOF'
units           metal
boundary        p p p
atom_style      atomic
newton          off

neighbor        2.0 bin
neigh_modify    every 10 delay 0 check no

read_data       water.lmp
mass            1 16
mass            2 2

pair_style      deepmd frozen_model.pb
pair_coeff      * *
EOF
}

# 1. Global virial with newton off (same vflag_global path used by deepmd/kk).
write_base_input in.abi_global_virial
cat >> in.abi_global_virial <<'EOF'
thermo_style    custom step pe press
run             0
EOF
mpiexec -n 1 lmp_mpi -log none -in in.abi_global_virial

# 2. 9-element centroid atomic virial (cvflag_atom != 0).
write_base_input in.abi_centroid_virial
cat >> in.abi_centroid_virial <<'EOF'
compute         csa all centroid/stress/atom NULL
compute         csa_xx all reduce sum c_csa[1]
thermo_style    custom step pe press c_csa_xx
run             0
EOF
mpiexec -n 1 lmp_mpi -log none -in in.abi_centroid_virial

# 3. 6-element atomic virial (vflag_atom != 0) must still fail with the
#    expected diagnostic rather than passing silently.
write_base_input in.abi_atomic_virial_6
cat >> in.abi_atomic_virial_6 <<'EOF'
compute         sa all stress/atom NULL
compute         sa_xx all reduce sum c_sa[1]
thermo_style    custom step pe c_sa_xx
run             0
EOF
set +e
atomic_virial_output=$(mpiexec -n 1 lmp_mpi -log none -in in.abi_atomic_virial_6 2>&1)
atomic_virial_status=$?
set -e
echo "${atomic_virial_output}"
if [[ "${atomic_virial_status}" -eq 0 ]]; then
    echo "ERROR: 6-element compute stress/atom unexpectedly succeeded." >&2
    exit 1
fi
if ! grep -Fq "6-element atomic virial is not supported" <<< "${atomic_virial_output}"; then
    echo "ERROR: missing expected 6-element atomic virial error message." >&2
    exit 1
fi
