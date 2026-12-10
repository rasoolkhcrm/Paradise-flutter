// People module (R-015; old R-097: deals carry buyer/seller names
// as plain text, so people are a simple register, not a deal
// dependency). List, add, edit, delete to trash (old R-047).
library;

import 'package:flutter/material.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_widgets.dart';
import 'package:paradise/pages/phase5_helpers.dart';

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
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(existing == null ? 'شخص جدید' : 'ویرایش شخص'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              phase5Field(label: 'نام', controller: nameController),
              phase5Field(
                label: 'تلفن',
                controller: phoneController,
                keyboardType: TextInputType.phone,
              ),
              phase5Field(
                label: 'نقش (خریدار / فروشنده / مالک / …)',
                controller: roleController,
              ),
              phase5Field(
                label: 'یادداشت',
                controller: notesController,
                maxLines: 3,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('ذخیره'),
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
    return Scaffold(
      appBar: AppBar(title: const Text('اشخاص')),
      body: _loading
          ? const Center(child: ParadiseSkeletonList())
          : _people.isEmpty
              ? const Center(
                  child: ParadiseEmptyState(
                    icon: Icons.people_outlined,
                    title: 'شخصی ثبت نشده است',
                    message: 'خریدار، فروشنده و مالک را اینجا ثبت کنید.',
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
                  itemCount: _people.length,
                  itemBuilder: (context, index) {
                    final person = _people[index];
                    return Padding(
                      padding: const EdgeInsets.only(
                        bottom: ParadiseSpacing.sm,
                      ),
                      child: ParadiseCard(
                        child: Row(
                          children: [
                            CircleAvatar(
                              backgroundColor: context.paradisePalette.primarySoft,
                              child: Text(
                                person.name.isNotEmpty
                                    ? person.name.characters.first
                                    : '?',
                              ),
                            ),
                            const SizedBox(width: ParadiseSpacing.md),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    person.name,
                                    style: ParadiseTypography.cardTitle(context.paradisePalette),
                                  ),
                                  if (person.role.isNotEmpty ||
                                      person.phone.isNotEmpty)
                                    Text(
                                      [
                                        person.role,
                                        person.phone,
                                      ].where((s) => s.isNotEmpty).join(' • '),
                                      style: ParadiseTypography.caption(context.paradisePalette),
                                    ),
                                ],
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: () => _editPerson(person),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline),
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
                    );
                  },
                ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _editPerson(),
        child: const Icon(Icons.add),
      ),
    );
  }
}
