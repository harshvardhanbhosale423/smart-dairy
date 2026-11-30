import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/services/backup_service.dart';
import '../../../core/services/local_database_service.dart';
import '../../../core/widgets/confirmation_dialog.dart';
import '../../auth/providers/auth_provider.dart';

class BackupRestoreScreen extends StatefulWidget {
  const BackupRestoreScreen({super.key});

  @override
  State<BackupRestoreScreen> createState() => _BackupRestoreScreenState();
}

class _BackupRestoreScreenState extends State<BackupRestoreScreen> {
  BackupStats? _stats;
  bool _isLoadingStats = true;
  bool _isProcessing = false;
  String _processMessage = '';

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  Future<void> _loadStats() async {
    setState(() => _isLoadingStats = true);
    final stats = await BackupService.getStats();
    if (mounted) {
      setState(() {
        _stats = stats;
        _isLoadingStats = false;
      });
    }
  }

  Future<void> _exportBackupFile() async {
    setState(() {
      _isProcessing = true;
      _processMessage = 'बॅकअप फाइल तयार होत आहे...';
    });

    try {
      await BackupService.shareBackupFile();
      await _loadStats();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('बॅकअप फाइल यशस्वीरित्या तयार झाली! कृपया ही फाइल Google Drive किंवा WhatsApp वर सेव्ह ठेवा. 📁'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('त्रुटी: $e'), backgroundColor: AppColors.error),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _syncToCloud() async {
    final user = context.read<AuthProvider>().currentUser;
    final ownerId = user?.uid ?? '';

    setState(() {
      _isProcessing = true;
      _processMessage = 'गुगल क्लाउडवर डेटा बॅकअप घेतला जात आहे...';
    });

    try {
      final res = await BackupService.backupToCloud(ownerId);
      await _loadStats();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('क्लाउड बॅकअप पूर्ण! (${res["customers"]} ग्राहक, ${res["entries"]} दूध नोंदी) ☁️✅'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('क्लाउड बॅकअप त्रुटी: $e'), backgroundColor: AppColors.error),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _restoreFromCloud() async {
    final user = context.read<AuthProvider>().currentUser;
    final ownerId = user?.uid ?? '';

    final confirm = await ConfirmationDialog.show(
      context,
      title: 'क्लाउडवरून डेटा परत मिळवायचा आहे का?',
      message: 'गुगल क्लाउडवर आधी सेव्ह असलेला सर्व ग्राहक व दूध नोंद डेटा या मोबाईलमध्ये रिस्टोअर केला जाईल.',
      confirmText: 'होय, डेटा रिस्टोअर करा',
    );

    if (confirm != true) return;

    setState(() {
      _isProcessing = true;
      _processMessage = 'क्लाउडवरून डेटा रिस्टोअर होत आहे...';
    });

    try {
      final res = await BackupService.restoreFromCloud(ownerId);
      await _loadStats();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('डेटा यशस्वीरित्या रिस्टोअर झाला! (${res["customers"]} ग्राहक, ${res["entries"]} दूध नोंदी) 📥'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('रिस्टोअर करताना त्रुटी: $e'), backgroundColor: AppColors.error),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  void _showFileRestoreDialog() {
    final textController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: const [
            Icon(Icons.restore_page_rounded, color: AppColors.darkGreen),
            SizedBox(width: 8),
            Text('बॅकअप फाइल रिस्टोअर', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'आपल्या आधीच्या JSON बॅकअप फाइलमधील मजकूर (Text) येथे पेस्ट करा किंवा फाईल निवडा:',
                style: TextStyle(fontSize: 13, color: AppColors.textMuted),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: textController,
                maxLines: 6,
                decoration: InputDecoration(
                  hintText: '{\n  "app": "Smart Dairy",\n  ...\n}',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  filled: true,
                  contentPadding: const EdgeInsets.all(12),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('रद्द करा'),
          ),
          ElevatedButton(
            onPressed: () async {
              final jsonStr = textController.text.trim();
              if (jsonStr.isEmpty) return;

              Navigator.pop(ctx);
              setState(() {
                _isProcessing = true;
                _processMessage = 'बॅकअप फाइलमधून डेटा रिस्टोअर होत आहे...';
              });

              try {
                final res = await BackupService.restoreFromBackupJson(jsonStr);
                await _loadStats();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('डेटा रिस्टोअर पूर्ण! (${res["customers"]} ग्राहक, ${res["entries"]} दूध नोंदी) 📥✅'),
                      backgroundColor: AppColors.success,
                    ),
                  );
                }
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('त्रुटी: $e'), backgroundColor: AppColors.error),
                  );
                }
              } finally {
                if (mounted) setState(() => _isProcessing = false);
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.darkGreen),
            child: const Text('डेटा रिस्टोअर करा'),
          ),
        ],
      ),
    );
  }

  void _resetAllData() async {
    final confirmed = await ConfirmationDialog.show(
      context: context,
      title: 'सर्व डेटा रिसेट करा (Reset All Data)?',
      message: 'तुम्हाला खरोखर सर्व जुना डेमो / टेस्ट डेटा कायमचा हटवायचा आहे का? ही कृती पूर्ववत करता येणार नाही.\n(नवीन डेअरी सुरू करण्यासाठी उपयुक्त)',
      confirmText: 'होय, रिसेट करा',
      cancelText: 'रद्द करा',
      isDestructive: true,
    );

    if (confirmed == true && mounted) {
      setState(() {
        _isProcessing = true;
        _processMessage = 'सर्व डेटा रिसेट होत आहे...';
      });

      try {
        await LocalDatabaseService().clearAllData();
        await _loadStats();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('सर्व डेटा यशस्वीरीत्या रिसेट झाला आहे!'),
              backgroundColor: AppColors.success,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('रिसेट करताना त्रुटी: $e'), backgroundColor: AppColors.error),
          );
        }
      } finally {
        if (mounted) setState(() => _isProcessing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: const Text('डेटा बॅकअप व रिस्टोअर'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'रिफ्रेश करा',
            onPressed: _loadStats,
          ),
        ],
      ),
      body: _isProcessing
          ? Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const CircularProgressIndicator(color: AppColors.darkGreen),
                  const SizedBox(height: 16),
                  Text(_processMessage, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                ],
              ),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 1. Top Safety Status Card
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [AppColors.darkGreen, AppColors.primaryGreen],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.darkGreen.withOpacity(0.25),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: const [
                            Icon(Icons.verified_user_rounded, color: AppColors.goldenYellow, size: 24),
                            SizedBox(width: 8),
                            Text(
                              '१००% सुरक्षित डेअरी डेटा',
                              style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'ॲप अनइन्स्टॉल झाले किंवा फोन बदलला तरी आपला डेटा कायम सुरक्षित राहण्यासाठी खालील बॅकअप सुविधा वापरा.',
                          style: TextStyle(color: Colors.white70, fontSize: 12.5),
                        ),
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              _statItem('ग्राहक', _stats?.customersCount ?? 0),
                              _statItem('दूध नोंदी', _stats?.milkEntriesCount ?? 0),
                              _statItem('पेमेंट्स', _stats?.paymentsCount ?? 0),
                              _statItem('मासिक बिले', _stats?.billsCount ?? 0),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            const Icon(Icons.history_rounded, size: 14, color: AppColors.goldenYellow),
                            const SizedBox(width: 6),
                            Text(
                              'शेवटचा बॅकअप: ${_stats?.lastBackupTime ?? "उपलब्ध नाही"}',
                              style: const TextStyle(color: Colors.white70, fontSize: 11),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 20),

                  // 2. Offline JSON File Backup Card
                  Card(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    elevation: 2,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: const [
                              Icon(Icons.folder_zip_rounded, color: AppColors.darkGreen, size: 22),
                              SizedBox(width: 8),
                              Text(
                                'ऑफलाइन फाईल बॅकअप (JSON File)',
                                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'सर्व डेटाची स्वतंत्र फाईल तयार करून Google Drive, WhatsApp किंवा फोनमध्ये सेव्ह करा.',
                            style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                          ),
                          const SizedBox(height: 14),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              onPressed: _exportBackupFile,
                              icon: const Icon(Icons.share_rounded, size: 18),
                              label: const Text(
                                'बॅकअप फाईल डाऊनलोड / शेअर करा',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.darkGreen,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: _showFileRestoreDialog,
                              icon: const Icon(Icons.restore_page_rounded, size: 18, color: AppColors.darkGreen),
                              label: const Text(
                                'बॅकअप फाईलमधून डेटा रिस्टोअर करा',
                                style: TextStyle(fontWeight: FontWeight.bold, color: AppColors.darkGreen),
                              ),
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(color: AppColors.darkGreen),
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 16),

                  // 3. Google Cloud Backup Card
                  Card(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    elevation: 2,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: const [
                              Icon(Icons.cloud_sync_rounded, color: Colors.blueAccent, size: 22),
                              SizedBox(width: 8),
                              Text(
                                'गुगल क्लाउड बॅकअप (Cloud Sync)',
                                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'इंटरनेट चालू असताना थेट क्लाउडवर संपूर्ण डेटा सुरक्षित ठेवण्यासाठी व परत मिळवण्यासाठी वापरा.',
                            style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                          ),
                          const SizedBox(height: 14),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              onPressed: _syncToCloud,
                              icon: const Icon(Icons.cloud_upload_rounded, size: 18),
                              label: const Text(
                                'आत्ताच क्लाउडवर बॅकअप घ्या (Sync Now)',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.blue.shade700,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: _restoreFromCloud,
                              icon: Icon(Icons.cloud_download_rounded, size: 18, color: Colors.blue.shade700),
                              label: Text(
                                'क्लाउडवरून डेटा परत मिळवा (Restore)',
                                style: TextStyle(fontWeight: FontWeight.bold, color: Colors.blue.shade700),
                              ),
                              style: OutlinedButton.styleFrom(
                                side: BorderSide(color: Colors.blue.shade700),
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 16),

                  // Safety tips
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.amber.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.amber.shade600),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: const [
                        Icon(Icons.info_outline_rounded, color: Colors.amber, size: 20),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'महत्त्वाची टीप: ॲप डिलीट करण्यापूर्वी किंवा दर आठवड्याला "बॅकअप फाईल डाऊनलोड / शेअर करा" बटणावर टॅप करून फाईल Google Drive किंवा WhatsApp वर सुरक्षित ठेवत जा.',
                            style: TextStyle(fontSize: 11.5, color: Colors.black87),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),

                  // Danger zone: Reset All Data for new delivery
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.error.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.error.withOpacity(0.3)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: const [
                            Icon(Icons.delete_forever_rounded, color: AppColors.error, size: 20),
                            SizedBox(width: 8),
                            Text(
                              'सर्व ॲप डेटा रिसेट करा (Reset All Data)',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: AppColors.error,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'नवीन डेअरीसाठी जुना डेमो किंवा टेस्ट डेटा पुसून ॲप स्वच्छ करायचे असल्यास खालील बटण वापरा.',
                          style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: _resetAllData,
                          icon: const Icon(Icons.restart_alt_rounded, size: 18, color: AppColors.error),
                          label: const Text('संपूर्ण डेटा रिसेट करा (Clear All)', style: TextStyle(color: AppColors.error, fontWeight: FontWeight.bold)),
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: AppColors.error),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 30),
                ],
              ),
            ),
    );
  }

  Widget _statItem(String label, int count) {
    return Column(
      children: [
        Text(
          count.toString(),
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
        ),
        Text(
          label,
          style: const TextStyle(color: Colors.white70, fontSize: 11),
        ),
      ],
    );
  }
}
