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
    volatile InetAddress mac;          // appris par la balise du Mac (UDP 5007)
    volatile int portMac = 5006;
    static final int PORT = 5005;
    WindowManager wm;
    LinearLayout boite;
    WindowManager.LayoutParams pBoite;
    double position = 3;   // hauteur du bas de l'écran en % (réglable depuis le Mac : position= dans reglages-tele.txt)
    TextView badge; String sensAffiche = "";
    TextView fr, ar;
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
        GradientDrawable fond = new GradientDrawable();
        fond.setColor(Color.argb(170, 0, 0, 0)); fond.setCornerRadius(18);
        boite.setBackground(fond);
        boite.setPadding(36, 14, 36, 18);
        ar = texte(20, Color.rgb(255, 225, 90));
        fr = texte(30, Color.WHITE);
        fr.setLines(2);                              // cadre fixe de 2 lignes : rien ne bouge
        ar.setLines(1);                              // ligne arabe fixe (en direct) : la fin de la phrase reste visible
        ar.setEllipsize(android.text.TextUtils.TruncateAt.START);
        ar.setTextSize(24);
        fr.setGravity(Gravity.CENTER_HORIZONTAL | Gravity.BOTTOM);
        boite.addView(ar); boite.addView(fr);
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
                    JSONObject j = new JSONObject(new String(pk.getData(), 0, pk.getLength(), "UTF-8"));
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
        // comme de vrais sous-titres : la nouvelle phrase remplace l'ancienne (pas de défilement)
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
        if (fr.getText().length() == 0) fr.setVisibility(View.VISIBLE);
        boite.setVisibility(View.VISIBLE);
        h.removeCallbacks(effacer); h.postDelayed(effacer, 8000);
    }

    void montrer(String f, String a, boolean info, double duree) {
        h.removeCallbacks(effacer);
        if (f.isEmpty() && a.isEmpty()) { boite.setVisibility(View.GONE); return; }
        fr.setText(f); fr.setVisibility(f.isEmpty() ? View.GONE : View.VISIBLE);
        fr.setTextColor(info ? Color.rgb(200, 200, 200) : Color.WHITE);
        ar.setText(a);
        // seulement le français si le Mac n'envoie pas d'arabe (cadre fixe de 2 lignes françaises)
        ar.setVisibility(a.isEmpty() ? View.GONE : View.VISIBLE);
        boite.setVisibility(View.VISIBLE);
        if (duree > 0) h.postDelayed(effacer, (long) (duree * 1000));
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
                    if (m.startsWith("SOUSTITRES")) {
                        String[] p = m.split(" ");
                        if (p.length > 1) portMac = Integer.parseInt(p[1]);
                        if (mac == null || !mac.equals(pk.getAddress())) Log.i(TAG, "Mac trouvé : " + pk.getAddress());
                        mac = pk.getAddress();
                    }
                } catch (java.net.SocketTimeoutException e) { }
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
            if (ctrl != null && mac != null && t - dernierLat > 5000 && rec.getTimestamp(ts, android.media.AudioTimestamp.TIMEBASE_MONOTONIC) == AudioRecord.SUCCESS) {
                double age = (System.nanoTime() - ts.nanoTime) / 1e6 - (lues - ts.framePosition) * 1000.0 / 16000;
                try { byte[] m = String.format(java.util.Locale.US, "LAT %.0f", age).getBytes("UTF-8"); ctrl.send(new DatagramPacket(m, m.length, mac, 5008)); } catch (Exception e) {}
                dernierLat = t;
            }
            if (ctrl != null && mac != null && t - dernierSens > 1000) {
                try { byte[] m = ("SENS " + sens).getBytes("UTF-8"); ctrl.send(new DatagramPacket(m, m.length, mac, 5008)); } catch (Exception e) {}
                dernierSens = t;
            }
            if (t - dernierLog > 1000) {
                Log.i(TAG, String.format("son RMS %.0f  mac=%s  connecté=%b", Math.sqrt(somme / Math.max(1, n)), mac, out != null));
                dernierLog = t; somme = 0; n = 0;
            }
            if (out == null && mac != null) {
                try { sock = new Socket(); sock.connect(new InetSocketAddress(mac, portMac), 1500); sock.setTcpNoDelay(true); out = sock.getOutputStream(); Log.i(TAG, "connecté au Mac"); }
                catch (Exception e) { out = null; try { Thread.sleep(500); } catch (InterruptedException x) {} }
            }
            if (out != null) {
                try { out.write(o, 0, 2 * k); }
                catch (Exception e) { Log.w(TAG, "Mac déconnecté"); try { sock.close(); } catch (Exception x) {} out = null; }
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
