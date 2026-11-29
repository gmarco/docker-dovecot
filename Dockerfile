# ---- STAGE 1: build fts_xapian ----
FROM alpine:3.24 AS builder

# Install build dependencies
RUN apk add --no-cache \
    git make g++ automake autoconf libtool dovecot-dev xapian-core-dev icu-dev sqlite-dev

# Build fts_xapian
WORKDIR /usr/src
RUN git clone https://github.com/grosjo/fts-xapian.git
WORKDIR /usr/src/fts-xapian
# Prepare build system (generate Makefile)
RUN autoupdate
RUN autoreconf -vi
RUN ./configure --with-dovecot=/usr/lib/dovecot
RUN make
RUN make install DESTDIR=/tmp/installroot

# ---- STAGE 2: runtime ----

FROM alpine:3.24

RUN apk upgrade --no-cache && \
    apk add --no-cache \
     dovecot dovecot-lmtpd dovecot-sqlite dovecot-pigeonhole-plugin dovecot-pigeonhole-plugin-ldap dovecot-fts-flatcurve postfix xapian-core icu-libs sqlite-libs

# Copy compiled plugin from builder stage
COPY --from=builder /tmp/installroot/usr/lib/dovecot/lib21_fts_xapian_plugin.so /usr/lib/dovecot/

COPY start.sh /start.sh

CMD /start.sh
