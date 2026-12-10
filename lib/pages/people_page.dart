// People module (R-015; old R-097: deals carry buyer/seller names
// as plain text, so people are a simple register, not a deal
// dependency). List, add, edit, delete to trash (old R-047).
library;

import 'package:flutter/material.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/ui/paradise_ui.dart';

class PeoplePage extends StatefulWidget {
  const PeoplePage({super.key, required this.store});

  final Phase5Store store;

  @override
  State<PeoplePage> createState() => _PeoplePageState();
}

class _PeoplePageState extends State<PeoplePage> {
  List<Person> _people = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final people = await widget.store.loadPeople();
    if (!mounted) return;
    setState(() {
      _people = people;
      _loading = false;
    });
  }

  Future<void> _editPerson([Person? existing]) async {
    final nameController = TextEditingController(text: existing?.name ?? '');
    final phoneController =
        TextEditingController(text: existing?.phone ?? '');
    final roleController = TextEditingController(text: existing?.role ?? '');
    final notesController =
        TextEditingController(text: existing?.notes ?? '');
    final saved = await showParadiseSheet<bool>(
      context: context,
      title: existing == null ? 'شخص جدید' : 'ویرایش شخص',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ParadiseTextField(
            controller: nameController,
            label: 'نام',
          ),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseTextField(
            controller: phoneController,
            label: 'تلفن',
            keyboardType: TextInputType.phone,
            normalizeDigits: true,
          ),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseTextField(
            controller: roleController,
            label: 'نقش (خریدار / فروشنده / مالک / …)',
          ),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseTextField(
            controller: notesController,
            label: 'یادداشت',
            maxLines: 3,
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          ParadiseButton(
            label: 'ذخیره',
            icon: Icons.check,
            fullWidth: true,
            onPressed: () => Navigator.of(context).pop(true),
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseTextButton(
            label: 'انصراف',
            onPressed: () => Navigator.of(context).pop(false),
          ),
        ],
      ),
    );
    if (saved != true || nameController.text.trim().isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await widget.store.upsertPerson(
      Person(
        id: existing?.id ?? newPhase5Id('person'),
        name: nameController.text.trim(),
        phone: normalizeDigits(phoneController.text.trim()),
        role: roleController.text.trim(),
        notes: notesController.text.trim(),
        createdAtMillis: existing?.createdAtMillis ?? now,
        updatedAtMillis: now,
      ),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Scaffold(
      appBar: const ParadiseAppBar(title: 'اشخاص'),
      body: _loading
          ? ListView(
              padding: const EdgeInsetsDirectional.all(
                ParadiseSpacing.pagePadding,
              ),
              children: const [ParadiseSkeletonList()],
            )
          : _people.isEmpty
              ? Center(
                  child: ParadiseEmptyState(
                    icon: Icons.people_outlined,
                    title: 'شخصی ثبت نشده است',
                    message: 'خریدار، فروشنده و مالک را اینجا ثبت کنید.',
                    actionLabel: 'شخص جدید',
                    onAction: () => _editPerson(),
                  ),
                )
              : ListView.builder(
                  // Bottom padding clears the floating action
                  // button (R-209): the last person must not slide
                  // under it.
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    ParadiseSpacing.pagePadding,
                    ParadiseSpacing.pagePadding,
                    ParadiseSpacing.pagePadding,
                    ParadiseSpacing.pagePadding + ParadiseSpacing.fabClearance,
                  ),
                  itemCount: _people.length,
                  itemBuilder: (context, index) {
                    final person = _people[index];
                    return ParadiseStaggeredEntrance(
                      // Cap the stagger so a long list still
                      // finishes its entrance inside 500 ms.
                      index: index > 8 ? 8 : index,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(
                          bottom: ParadiseSpacing.cardGap,
                        ),
                        child: ParadiseCard(
                          child: Row(
                            children: [
                              CircleAvatar(
                                backgroundColor: palette.primarySoft,
                                child: Text(
                                  person.name.isNotEmpty
                                      ? person.name.characters.first
                                      : '?',
                                  style: ParadiseTypography.cardTitle(
                                    palette,
                                  ).copyWith(color: palette.primary),
                                ),
                              ),
                              const SizedBox(width: ParadiseSpacing.md),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      person.name,
                                      style: ParadiseTypography.cardTitle(
                                        palette,
                                      ),
                                    ),
                                    if (person.role.isNotEmpty ||
                                        person.phone.isNotEmpty)
                                      Text(
                                        [
                                          person.role,
                                          person.phone,
                                        ].where((s) => s.isNotEmpty).join(' • '),
                                        style: ParadiseTypography.caption(
                                          palette,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              ParadiseIconButton(
                                icon: Icons.edit_outlined,
                                tooltip: 'ویرایش',
                                onPressed: () => _editPerson(person),
                              ),
                              ParadiseIconButton(
                                icon: Icons.delete_outline,
                                tooltip: 'حذف',
                                onPressed: () async {
                                  final confirmed = await confirmDelete(
                                    context,
                                    'حذف ${person.name}',
                                  );
                                  if (!confirmed) return;
                                  await widget.store.deletePerson(person, '');
                                  await _load();
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _editPerson(),
        tooltip: 'شخص جدید',
        child: const Icon(Icons.add),
      ),
    );
  }
}
