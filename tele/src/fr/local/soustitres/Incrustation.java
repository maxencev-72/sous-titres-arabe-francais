package fr.local.soustitres;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Intent;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioPlaybackCaptureConfiguration;
import android.media.AudioRecord;
import android.media.projection.MediaProjection;
import android.media.projection.MediaProjectionManager;
import android.content.pm.ServiceInfo;
import android.util.Log;
import java.io.OutputStream;
import java.io.InputStream;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import android.graphics.Color;
import android.graphics.PixelFormat;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.text.Layout;
import android.text.StaticLayout;
import java.util.ArrayList;
import org.json.JSONObject;
import java.net.DatagramPacket;
import java.net.DatagramSocket;

// Écoute le Mac (UDP 5005) et affiche le sous-titre par-dessus n'importe quelle appli (Shahid, Netflix…)
public class Incrustation extends Service {
    static volatile boolean enMarche = false;
    static volatile String sens = "ar-fr";      // sens des sous-titres, annoncé au Mac (UDP 5008)
    static final String TAG = "SousTitres";
    MediaProjection projection;
    volatile InetAddress mac;          // candidat, appris par la balise du Mac (UDP 5007) — pas encore vérifié
    volatile InetAddress macVerifie;   // Mac appairé : poignée de main réussie (seul accepté pour les sous-titres)
    volatile boolean connecte = false;
    volatile InetAddress refuse; volatile long refuseJusqua = 0; boolean refusAffiche = false;
    volatile int portMac = 5006;
    // séance (4/12) : clé dérivée du jeton et des deux nonces de la poignée de main ; numéros croissants dans chaque
    // sens : un message intercepté puis renvoyé, ou venu d'une séance précédente, est ignoré
    static final class Seance {
        final byte[] cle;
        final java.util.concurrent.atomic.AtomicLong envoi = new java.util.concurrent.atomic.AtomicLong();
        volatile long dernierRecu = 0;
        Seance(byte[] cle) { this.cle = cle; }
    }
    volatile Seance seance;   // remplacée d'un bloc à chaque poignée de main réussie

    // Appairage (4/12) : jeton secret partagé avec le Mac, mis dans l'appli par tele/construire.sh (classe Jeton générée)
    static byte[] hmacCle(byte[] cle, byte[]... parts) throws Exception {
        Mac m = Mac.getInstance("HmacSHA256");
        m.init(new SecretKeySpec(cle, "HmacSHA256"));
        for (byte[] p : parts) m.update(p);
        return m.doFinal();
    }
    static byte[] hmac(byte[]... parts) throws Exception { return hmacCle(Jeton.JETON.getBytes("UTF-8"), parts); }
    static String hex(byte[] b) { StringBuilder sb = new StringBuilder(); for (byte x : b) sb.append(String.format("%02x", x & 0xff)); return sb.toString(); }
    static String ip(InetAddress a) { String t = a.getHostAddress(); int i = t.indexOf('%'); if (i >= 0) t = t.substring(0, i); if (t.startsWith("::ffff:")) t = t.substring(7); return t; }
    // message UDP du Mac : contenu + « \n » + numéro + « \n » + HMAC(clé de séance, "m2t\n" + numéro + "\n" + contenu) ;
    // renvoie le contenu, ou null si la signature est fausse ou le numéro déjà vu
    String verifier(byte[] d, int n) {
        try {
            Seance se = seance; if (se == null) return null;
            int i = n - 1; while (i >= 0 && d[i] != '\n') i--;
            if (i < 1 || n - i - 1 != 64) return null;
            int j = i - 1; while (j >= 0 && d[j] != '\n') j--;
            if (j < 0) return null;
            String num = new String(d, j + 1, i - j - 1, "UTF-8");
            long no = Long.parseLong(num);
            if (no <= se.dernierRecu) return null;
            byte[] corps = java.util.Arrays.copyOfRange(d, 0, j);
            String attendu = hex(hmacCle(se.cle, ("m2t\n" + num + "\n").getBytes("UTF-8"), corps));
            String recu = new String(d, i + 1, 64, "UTF-8");
            if (!MessageDigest.isEqual(attendu.getBytes("UTF-8"), recu.getBytes("UTF-8"))) return null;
            se.dernierRecu = no;
            return new String(corps, "UTF-8");
        } catch (Exception e) { return null; }
    }
    byte[] signer(String m) throws Exception {
        Seance se = seance; if (se == null) throw new IllegalStateException("pas de séance");
        String num = Long.toString(se.envoi.incrementAndGet());
        byte[] c = hmacCle(se.cle, ("t2m\n" + num + "\n").getBytes("UTF-8"), m.getBytes("UTF-8"));
        return (m + "\n" + num + "\n" + hex(c)).getBytes("UTF-8");
    }
    static void lireTout(InputStream in, byte[] b) throws Exception {
        int k = 0; while (k < b.length) { int r = in.read(b, k, b.length - k); if (r < 0) throw new java.io.EOFException(); k += r; }
    }
    // Poignée de main avec le Mac (aucun son envoyé avant) — voir src/Tele.swift
    boolean poigneeDeMain(Socket sock) {
        try {
            sock.setSoTimeout(3000);
            InputStream in = sock.getInputStream(); OutputStream out = sock.getOutputStream();
            byte[] d = new byte[19]; lireTout(in, d);
            if (d[0] != 'S' || d[1] != 'T' || d[2] != '1') return false;
            byte[] nM = java.util.Arrays.copyOfRange(d, 3, 19);
            byte[] ipT = ip(sock.getLocalAddress()).getBytes("UTF-8"), ipM = ip(sock.getInetAddress()).getBytes("UTF-8");
            byte[] nT = new byte[16]; new SecureRandom().nextBytes(nT);
            byte[] preuve = hmac("tele".getBytes("UTF-8"), nM, ipT, ipM);
            byte[] r = new byte[48]; System.arraycopy(preuve, 0, r, 0, 32); System.arraycopy(nT, 0, r, 32, 16);
            out.write(r); out.flush();
            byte[] rep = new byte[32]; lireTout(in, rep);
            boolean ok = MessageDigest.isEqual(rep, hmac("mac".getBytes("UTF-8"), nT, ipT, ipM));
            if (ok) {
                sock.setSoTimeout(0);
                // nouvelle séance : nouvelle clé, numéros repartant de zéro (avant « connecte »)
                seance = new Seance(hmac("seance".getBytes("UTF-8"), nM, nT));
            }
            return ok;
        } catch (Exception e) { Log.w(TAG, "poignée de main", e); return false; }
    }
    static final int PORT = 5005;
    WindowManager wm;
    LinearLayout boite;
    WindowManager.LayoutParams pBoite;
    double position = 3;   // hauteur du bas de l'écran en % (réglable depuis le Mac : position= dans reglages-tele.txt)
    TextView badge; String sensAffiche = "";
    TextView fr, ar;
    LinearLayout lignesBox;
    final ArrayList<String> lignes = new ArrayList<String>();   // lignes françaises à l'écran, de haut en bas
    static final int LIGNES_MAX = 3;
    long dernierTexte = 0;
    final Handler h = new Handler(Looper.getMainLooper());
    final Runnable effacer = new Runnable() { public void run() { montrer("", "", false, 0); } };
    volatile boolean actif = true;
    String dernier = "";

    @Override public IBinder onBind(Intent i) { return null; }

    @Override public void onCreate() {
        super.onCreate();
        NotificationManager nm = getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel("st", "Sous-titres", NotificationManager.IMPORTANCE_MIN));
        Notification n = new Notification.Builder(this, "st").setContentTitle("Sous-titres FR")
            .setSmallIcon(android.R.drawable.ic_menu_info_details).build();
        startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION);
        enMarche = true;

        wm = (WindowManager) getSystemService(WINDOW_SERVICE);
        boite = new LinearLayout(this);
        boite.setOrientation(LinearLayout.VERTICAL);
        boite.setGravity(Gravity.CENTER_HORIZONTAL);
        // style « YouTube » (4/12) : chaque ligne sur sa propre bande sombre, les lignes remontent quand une
        // nouvelle arrive en bas (la fin de la réplique précédente reste au-dessus : on suit l'ordre des phrases)
        ar = texte(24, Color.rgb(255, 225, 90));
        ar.setLines(1);                              // ligne arabe fixe (en direct) : la fin de la phrase reste visible
        ar.setEllipsize(android.text.TextUtils.TruncateAt.START);
        ar.setBackgroundColor(Color.argb(200, 8, 8, 8)); ar.setPadding(18, 4, 18, 6);
        fr = texte(30, Color.WHITE);                 // sert de modèle pour mesurer la largeur des lignes
        lignesBox = new LinearLayout(this);
        lignesBox.setOrientation(LinearLayout.VERTICAL);
        lignesBox.setGravity(Gravity.START);
        boite.addView(ar); boite.addView(lignesBox);
        boite.setVisibility(View.GONE);
        largeur = (int) (getResources().getDisplayMetrics().widthPixels * 0.80);

        WindowManager.LayoutParams p = new WindowManager.LayoutParams(
            largeur, WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE | WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT);
        p.gravity = Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL;
        p.y = (int) (getResources().getDisplayMetrics().heightPixels * position / 100);   // tout en bas par défaut
        pBoite = p;
        p.windowAnimations = 0;                      // pas d'animation de la fenêtre
        wm.addView(boite, p);
        // petit repère discret en haut à droite : sens actif des sous-titres
        badge = new TextView(this);
        badge.setTextSize(15); badge.setTextColor(Color.argb(210, 255, 255, 255)); badge.setTypeface(Typeface.DEFAULT_BOLD);
        GradientDrawable fb = new GradientDrawable(); fb.setColor(Color.argb(120, 0, 0, 0)); fb.setCornerRadius(12);
        badge.setBackground(fb); badge.setPadding(18, 6, 18, 6);
        WindowManager.LayoutParams pb = new WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE | WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT);
        pb.gravity = Gravity.TOP | Gravity.RIGHT; pb.x = 30; pb.y = 24; pb.windowAnimations = 0;
        wm.addView(badge, pb);
        majBadge();
        demarrerEcoute();
    }

    void majBadge() {
        if (!sens.equals(sensAffiche)) {
            sensAffiche = sens;
            badge.setText("fr-ar".equals(sens) ? "Sous-titres  FR → عربي" : "Sous-titres  عربي → FR");
            badge.setVisibility(View.VISIBLE);            // visible 5 s seulement, à l'allumage et au changement
            final String s0 = sens;
            h.postDelayed(new Runnable() { public void run() { if (s0.equals(sensAffiche)) badge.setVisibility(View.GONE); } }, 5000);
        }
        h.postDelayed(new Runnable() { public void run() { if (actif) majBadge(); } }, 1000);
    }

    TextView texte(float sp, int couleur) {
        TextView t = new TextView(this);
        t.setTextSize(sp); t.setTextColor(couleur);
        t.setTypeface(Typeface.DEFAULT_BOLD);
        t.setGravity(Gravity.CENTER);
        t.setShadowLayer(6, 2, 2, Color.BLACK);
        t.setMaxLines(3);
        t.setMaxWidth((int) (getResources().getDisplayMetrics().widthPixels * 0.86));
        t.setVisibility(View.GONE);
        return t;
    }

    void demarrerEcoute() { new Thread(new Runnable() { public void run() { ecouter(); } }, "udp").start(); }

    void ecouter() {
        try (DatagramSocket s = new DatagramSocket(PORT)) {
            byte[] tampon = new byte[8192];
            while (actif) {
                DatagramPacket pk = new DatagramPacket(tampon, tampon.length);
                s.receive(pk);
                try {
                    InetAddress v = macVerifie;
                    if (v == null || !v.equals(pk.getAddress())) continue;          // seulement le Mac appairé
                    String corps = verifier(pk.getData(), pk.getLength());
                    if (corps == null) continue;                                     // signature fausse : ignoré
                    JSONObject j = new JSONObject(corps);
                    final String f = j.optString("fr"), a = j.optString("ar");
                    final boolean info = j.optBoolean("info");
                    final double duree = j.optDouble("duree", 6);
                    final boolean ajout = j.optBoolean("ajout");
                    if (j.has("position")) {
                        final double pos = Math.max(0, Math.min(60, j.optDouble("position", position)));
                        if (pos != position) {
                            position = pos;
                            h.post(new Runnable() { public void run() {
                                if (pBoite == null || boite == null) return;
                                pBoite.y = (int) (getResources().getDisplayMetrics().heightPixels * position / 100);
                                try { wm.updateViewLayout(boite, pBoite); } catch (Exception e) { }
                            } });
                        }
                    }
                    if (j.optBoolean("direct")) {
                        final String ah = j.optString("arh");
                        h.post(new Runnable() { public void run() { arabeDirect(a, ah); } });
                        continue;
                    }
                    h.post(new Runnable() { public void run() { if (ajout) ajouter(f, a); else montrer(f, a, info, duree); } });
                } catch (Exception e) { /* paquet illisible : ignoré */ }
            }
        } catch (Exception e) { h.postDelayed(new Runnable() { public void run() { demarrerEcoute(); } }, 3000); }
    }

    // Sous-titres « en direct » : les morceaux s'ajoutent en bas, les anciens remontent (2 lignes fixes)
    int largeur;
    final ArrayList<String> morceaux = new ArrayList<String>();
    long dernierAjout = 0;
    void ajouter(String f, String a) {
        // la nouvelle phrase s'ajoute en bas, les lignes précédentes remontent (voir montrer)
        dernierAjout = System.currentTimeMillis();
        if (f.isEmpty()) return;
        montrer(f, a, false, 8);
    }

    // Arabe en direct : mots confirmés en jaune vif, mots encore incertains en jaune pâle ; le français ne bouge pas
    void arabeDirect(String stable, String hyp) {
        if (!"ar-fr".equals(sens)) return;
        String t = stable.isEmpty() ? hyp : (hyp.isEmpty() ? stable : stable + " " + hyp);
        if (t.isEmpty()) return;
        android.text.SpannableString sp = new android.text.SpannableString(t);
        if (!hyp.isEmpty()) sp.setSpan(new android.text.style.ForegroundColorSpan(Color.argb(170, 255, 240, 170)),
                t.length() - hyp.length(), t.length(), android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
        ar.setText(sp); ar.setVisibility(View.VISIBLE);
        boite.setVisibility(View.VISIBLE);
        h.removeCallbacks(effacer); h.postDelayed(effacer, 8000);
    }

    // découpe un texte en lignes qui tiennent dans la largeur (mot par mot, comme les sous-titres YouTube)
    ArrayList<String> couper(String t) {
        ArrayList<String> r = new ArrayList<String>();
        android.text.TextPaint pt = fr.getPaint();
        float max = largeur - 2 * 18 - 8;
        StringBuilder l = new StringBuilder();
        for (String mot : t.trim().split("\\s+")) {
            String essai = l.length() == 0 ? mot : l + " " + mot;
            if (l.length() > 0 && pt.measureText(essai) > max) { r.add(l.toString()); l = new StringBuilder(mot); }
            else { l = new StringBuilder(essai); }
        }
        if (l.length() > 0) r.add(l.toString());
        return r;
    }

    TextView ligne(String t, int couleur) {
        TextView v = new TextView(this);
        v.setTextSize(30); v.setTextColor(couleur); v.setTypeface(Typeface.DEFAULT);
        v.setSingleLine(true); v.setText(t);
        v.setBackgroundColor(Color.argb(200, 8, 8, 8)); v.setPadding(18, 2, 18, 6);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.gravity = Gravity.START;                  // lignes alignées à gauche, le bloc entier est centré
        v.setLayoutParams(lp);
        return v;
    }

    void dessinerLignes(int couleur) {
        lignesBox.removeAllViews();
        for (String l : lignes) lignesBox.addView(ligne(l, couleur));
        lignesBox.setVisibility(lignes.isEmpty() ? View.GONE : View.VISIBLE);
    }

    void montrer(String f, String a, boolean info, double duree) {
        h.removeCallbacks(effacer);
        if (f.isEmpty() && a.isEmpty()) { lignes.clear(); dessinerLignes(Color.WHITE); boite.setVisibility(View.GONE); return; }
        long t = System.currentTimeMillis();
        if (info || t - dernierTexte > 4000) lignes.clear();       // message d'info, ou après un silence : on repart à vide
        if (!f.isEmpty()) {
            lignes.addAll(couper(f));
            while (lignes.size() > LIGNES_MAX) lignes.remove(0);   // les plus anciennes sortent par le haut
            dernierTexte = t;
        }
        dessinerLignes(info ? Color.rgb(200, 200, 200) : Color.WHITE);
        ar.setText(a);
        ar.setVisibility(a.isEmpty() ? View.GONE : View.VISIBLE);
        boite.setVisibility(View.VISIBLE);
        if (duree > 0) h.postDelayed(effacer, (long) (duree * 1000));
        if (info) lignes.clear();                                    // l'info ne reste pas comme « ligne précédente »
    }

    @Override public int onStartCommand(Intent i, int f, int id) {
        if (i != null && projection == null && i.hasExtra("data")) {
            MediaProjectionManager mpm = (MediaProjectionManager) getSystemService(MEDIA_PROJECTION_SERVICE);
            projection = mpm.getMediaProjection(i.getIntExtra("code", 0), (Intent) i.getParcelableExtra("data"));
            new Thread(new Runnable() { public void run() { balise(); } }, "balise").start();
            new Thread(new Runnable() { public void run() { capter(); } }, "capture").start();
            montrer("Sous-titres FR allumés — recherche du Mac…", "", true, 6);
            h.postDelayed(new Runnable() { public void run() {
                if (mac == null && actif) montrer("Mac introuvable : vérifiez qu'il est allumé et sur le même Wi-Fi", "", true, 10);
            } }, 8000);
        }
        return START_NOT_STICKY;
    }

    // Balise du Mac : « SOUSTITRES 5006 » diffusée toutes les 2 s
    void balise() {
        try (DatagramSocket s = new DatagramSocket(null)) {
            s.setReuseAddress(true); s.bind(new InetSocketAddress(5007)); s.setSoTimeout(1000);
            byte[] t = new byte[256];
            while (actif) {
                try {
                    DatagramPacket pk = new DatagramPacket(t, t.length); s.receive(pk);
                    String m = new String(pk.getData(), 0, pk.getLength(), "UTF-8").trim();
                    if (!m.startsWith("SOUSTITRES ") || connecte) continue;           // connecté : on garde le Mac vérifié
                    if (pk.getAddress().equals(refuse) && System.currentTimeMillis() < refuseJusqua) continue;
                    String[] p = m.split(" ");
                    int port = p.length > 1 ? Integer.parseInt(p[1]) : 5006;
                    if (port < 1024 || port > 65535) continue;
                    portMac = port;
                    if (mac == null || !mac.equals(pk.getAddress())) Log.i(TAG, "Mac candidat : " + pk.getAddress());
                    mac = pk.getAddress();
                } catch (java.net.SocketTimeoutException e) { } catch (Exception e) { /* balise illisible : ignorée */ }
            }
        } catch (Exception e) { Log.e(TAG, "balise", e); }
    }

    // Capture du son des applis (Shahid…) en 16 kHz mono, envoyé au Mac par TCP
    void capter() {
        AudioPlaybackCaptureConfiguration conf = new AudioPlaybackCaptureConfiguration.Builder(projection)
            .addMatchingUsage(AudioAttributes.USAGE_MEDIA).addMatchingUsage(AudioAttributes.USAGE_GAME)
            .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN).build();
        AudioFormat fmt = new AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setSampleRate(16000).setChannelMask(AudioFormat.CHANNEL_IN_MONO).build();
        AudioRecord rec;
        try {
            rec = new AudioRecord.Builder().setAudioFormat(fmt).setBufferSizeInBytes(32000)
                .setAudioPlaybackCaptureConfig(conf).build();
        } catch (Exception e) { Log.e(TAG, "AudioRecord", e); h.post(new Runnable() { public void run() { montrer("Capture du son impossible", "", true, 8); } }); return; }
        rec.startRecording();
        short[] b = new short[1600];             // 100 ms
        byte[] o = new byte[3200];
        Socket sock = null; OutputStream out = null;
        long dernierLog = 0, dernierSens = 0, dernierLat = 0, lues = 0; double somme = 0; int n = 0;
        android.media.AudioTimestamp ts = new android.media.AudioTimestamp();
        DatagramSocket ctrl = null;
        try { ctrl = new DatagramSocket(); } catch (Exception e) {}
        while (actif) {
            int k = rec.read(b, 0, b.length);
            if (k <= 0) continue;
            for (int i = 0; i < k; i++) { somme += (double) b[i] * b[i]; o[2 * i] = (byte) b[i]; o[2 * i + 1] = (byte) (b[i] >> 8); }
            n += k; lues += k;
            long t = System.currentTimeMillis();
            // âge du son capté au moment de l'envoi (latence de la capture), envoyé au Mac toutes les 5 s
            InetAddress mv = macVerifie;
            if (ctrl != null && connecte && mv != null && t - dernierLat > 5000 && rec.getTimestamp(ts, android.media.AudioTimestamp.TIMEBASE_MONOTONIC) == AudioRecord.SUCCESS) {
                double age = (System.nanoTime() - ts.nanoTime) / 1e6 - (lues - ts.framePosition) * 1000.0 / 16000;
                try { byte[] m = signer(String.format(java.util.Locale.US, "LAT %.0f", age)); ctrl.send(new DatagramPacket(m, m.length, mv, 5008)); } catch (Exception e) {}
                dernierLat = t;
            }
            if (ctrl != null && connecte && mv != null && t - dernierSens > 1000) {
                try { byte[] m = signer("SENS " + sens); ctrl.send(new DatagramPacket(m, m.length, mv, 5008)); } catch (Exception e) {}
                dernierSens = t;
            }
            if (t - dernierLog > 1000) {
                Log.i(TAG, String.format("son RMS %.0f  mac=%s  connecté=%b", Math.sqrt(somme / Math.max(1, n)), mac, out != null));
                dernierLog = t; somme = 0; n = 0;
            }
            if (out == null && mac != null) {
                InetAddress cand = mac;
                try {
                    sock = new Socket(); sock.connect(new InetSocketAddress(cand, portMac), 1500); sock.setTcpNoDelay(true);
                    if (poigneeDeMain(sock)) {
                        macVerifie = cand; connecte = true; out = sock.getOutputStream(); refusAffiche = false;
                        Log.i(TAG, "connecté au Mac (appairage vérifié)");
                    } else {
                        try { sock.close(); } catch (Exception x) {}
                        refuse = cand; refuseJusqua = System.currentTimeMillis() + 30000; mac = null;
                        Log.w(TAG, "Mac refusé (appairage) : " + cand);
                        if (!refusAffiche) { refusAffiche = true; h.post(new Runnable() { public void run() {
                            montrer("Mac refusé : appairage différent (réinstaller l'appli télé avec tele/construire.sh)", "", true, 10); } }); }
                    }
                }
                catch (Exception e) { out = null; try { Thread.sleep(500); } catch (InterruptedException x) {} }
            }
            if (out != null) {
                try { out.write(o, 0, 2 * k); }
                catch (Exception e) { Log.w(TAG, "Mac déconnecté"); try { sock.close(); } catch (Exception x) {} out = null; connecte = false; }
            }
        }
        rec.stop(); rec.release();
        try { if (sock != null) sock.close(); } catch (Exception e) {}
    }

    @Override public void onDestroy() {
        actif = false; enMarche = false;
        if (projection != null) projection.stop();
        try { wm.removeView(boite); } catch (Exception e) {}
        try { wm.removeView(badge); } catch (Exception e) {}
        super.onDestroy();
    }
}
